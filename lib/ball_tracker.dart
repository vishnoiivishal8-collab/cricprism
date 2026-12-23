// ball_tracker.dart
// On-device AI ball tracking for CricPrism.
//
//   CameraImage (YUV420) --> background isolate: ROI crop + YUV->RGB + TFLite (YOLOv8n)
//        --> detections --> 2D constant-velocity Kalman track (gating, 1-3 frame bridging)
//        --> TrackedDelivery (release / bounce / impact, km/h, confidence)
//
// Safe by design: if assets/ball_detect.tflite is missing or fails to load, nothing throws;
// [BallTracker.isModelLoaded] stays false and the caller keeps using MotionRadar.
//
// Only packages: camera (type only), tflite_flutter. The model is created inside a worker
// isolate, so preprocessing + inference never run on the UI isolate.

import 'dart:async';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:camera/camera.dart' show CameraImage;
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter/services.dart' show rootBundle;
import 'package:tflite_flutter/tflite_flutter.dart' show Interpreter, InterpreterOptions;

// ============================================================================
//  Public data types
// ============================================================================

enum TrackerState { off, loading, unavailable, calibrating, armed, tracking, locked, rejected }

class TrackerStatus {
  final TrackerState state;
  final String text;
  final double confidence;
  const TrackerStatus(this.state, this.text, {this.confidence = 0});
}

/// One tracked ball position. [x]/[y] are SCREEN fractions (0..1), [tSec] is capture time.
class TrackedPoint {
  final double x;
  final double y;
  final double tSec;
  final double confidence;

  /// True when the point was bridged by the Kalman prediction (missed detection).
  final bool predicted;
  const TrackedPoint(this.x, this.y, this.tSec, this.confidence, {this.predicted = false});
}

/// A tracked point mapped onto the pitch plane (metres). z = distance from the batter's stumps.
class GroundPoint {
  final double xM;
  final double zM;
  final double tSec;
  const GroundPoint(this.xM, this.zM, this.tSec);
}

class TrackedDelivery {
  final List<TrackedPoint> points;
  final List<GroundPoint> ground;
  final TrackedPoint release;
  final TrackedPoint? bounce;
  final TrackedPoint impact;
  final bool bounceEstimated;
  final double releaseX;
  final double releaseZ;
  final double bounceX;
  final double bounceZ;

  /// Lateral position (m) where the path crosses the stump line.
  final double impactX0;
  final double speedKmh;
  final double avgKmh;
  final double pitchM;
  final double confidence;
  final int measuredCount;
  final int bridgedCount;
  final bool manual;

  const TrackedDelivery({
    required this.points,
    required this.ground,
    required this.release,
    required this.bounce,
    required this.impact,
    required this.bounceEstimated,
    required this.releaseX,
    required this.releaseZ,
    required this.bounceX,
    required this.bounceZ,
    required this.impactX0,
    required this.speedKmh,
    required this.avgKmh,
    required this.pitchM,
    required this.confidence,
    required this.measuredCount,
    required this.bridgedCount,
    required this.manual,
  });

  /// Lateral position (m) at distance [z] (m from the batter's stumps), interpolated along the
  /// tracked ground path; short linear extrapolation past either end. Null when unknown.
  double? xAtZ(double z) {
    final int n = ground.length;
    if (n < 2) return null;
    for (int i = 0; i < n - 1; i++) {
      final GroundPoint a = ground[i];
      final GroundPoint b = ground[i + 1];
      final double lo = min(a.zM, b.zM);
      final double hi = max(a.zM, b.zM);
      if (z >= lo && z <= hi && (b.zM - a.zM).abs() > 1e-6) {
        return a.xM + (b.xM - a.xM) * ((z - a.zM) / (b.zM - a.zM));
      }
    }
    final GroundPoint s = ground.first;
    final GroundPoint e = ground.last;
    final bool nearEnd = (z - e.zM).abs() < (z - s.zM).abs();
    final GroundPoint edge = nearEnd ? e : s;
    final GroundPoint inner = nearEnd ? ground[n - 2] : ground[1];
    if ((z - edge.zM).abs() > 4.0 || (edge.zM - inner.zM).abs() < 1e-6) return null;
    final double slope = (edge.xM - inner.xM) / (edge.zM - inner.zM);
    return edge.xM + slope * (z - edge.zM);
  }
}

/// Human-marked point (video analysis). x/y are fractions of the displayed frame.
class MarkPoint {
  final double x;
  final double y;
  final double tSec;
  const MarkPoint(this.x, this.y, this.tSec);
}

// ============================================================================
//  Calibration: screen box <-> pitch metres, screen <-> camera frame
// ============================================================================

class PitchCalibration {
  final double pitchM;
  final double screenAspect;
  final double boxL;
  final double boxR;
  final double boxT;
  final double boxB;
  final double laneWidthM;

  const PitchCalibration({
    required this.pitchM,
    required this.screenAspect,
    this.boxL = 0.34,
    this.boxR = 0.66,
    this.boxT = 0.14,
    this.boxB = 0.72,
    this.laneWidthM = 3.05,
  });

  double _visX(double fa) => fa > screenAspect ? screenAspect / fa : 1.0;
  double _visY(double fa) => fa < screenAspect ? fa / screenAspect : 1.0;

  /// Frame fractions -> screen fractions through the BoxFit.cover crop.
  (double, double) frameToScreen(double fx, double fy, double frameAspect) =>
      (0.5 + (fx - 0.5) / _visX(frameAspect), 0.5 + (fy - 0.5) / _visY(frameAspect));

  (double, double) screenToFrame(double sx, double sy, double frameAspect) =>
      (0.5 + (sx - 0.5) * _visX(frameAspect), 0.5 + (sy - 0.5) * _visY(frameAspect));

  /// Region of the camera frame (fractions x0,y0,x1,y1) that covers the corridor plus margin.
  List<double> roiFrame(double frameAspect, {double margin = 0.05}) {
    final (double a, double b) = screenToFrame(boxL - margin, boxT - margin, frameAspect);
    final (double c, double d) = screenToFrame(boxR + margin, boxB + margin, frameAspect);
    double x0 = min(a, c).clamp(0.0, 1.0).toDouble();
    double y0 = min(b, d).clamp(0.0, 1.0).toDouble();
    double x1 = max(a, c).clamp(0.0, 1.0).toDouble();
    double y1 = max(b, d).clamp(0.0, 1.0).toDouble();
    if (x1 - x0 < 0.2) {
      final double m = (x0 + x1) / 2;
      x0 = (m - 0.1).clamp(0.0, 0.8).toDouble();
      x1 = x0 + 0.2;
    }
    if (y1 - y0 < 0.2) {
      final double m = (y0 + y1) / 2;
      y0 = (m - 0.1).clamp(0.0, 0.8).toDouble();
      y1 = y0 + 0.2;
    }
    return <double>[x0, y0, x1, y1];
  }

  bool inCorridor(double sx, double sy, {double mx = 0.05, double my = 0.07}) =>
      sx >= boxL - mx && sx <= boxR + mx && sy >= boxT - my && sy <= boxB + my;

  /// Distance from the batter's stumps. [stumpsAtBottom]: the stump line is the bottom of the box.
  double zOf(double sy, bool stumpsAtBottom) {
    final double f = stumpsAtBottom ? (boxB - sy) : (sy - boxT);
    return f / (boxB - boxT) * pitchM;
  }

  double xOf(double sx) => (sx - (boxL + boxR) / 2) / (boxR - boxL) * laneWidthM;

  double yOfZ(double z, bool stumpsAtBottom) {
    final double f = z / pitchM * (boxB - boxT);
    return stumpsAtBottom ? boxB - f : boxT + f;
  }

  double xScreenOf(double xM) => (boxL + boxR) / 2 + xM / laneWidthM * (boxR - boxL);

  @override
  bool operator ==(Object other) =>
      other is PitchCalibration &&
      other.pitchM == pitchM &&
      other.screenAspect == screenAspect &&
      other.boxL == boxL &&
      other.boxR == boxR &&
      other.boxT == boxT &&
      other.boxB == boxB &&
      other.laneWidthM == laneWidthM;

  @override
  int get hashCode => Object.hash(pitchM, screenAspect, boxL, boxR, boxT, boxB, laneWidthM);
}

// ============================================================================
//  2D constant-velocity Kalman filter (pure Dart)
// ============================================================================

class _Axis {
  double x = 0;
  double v = 0;
  double p00 = 1;
  double p01 = 0;
  double p11 = 1;

  void init(double pos, double posVar, double velVar) {
    x = pos;
    v = 0;
    p00 = posVar;
    p01 = 0;
    p11 = velVar;
  }

  void predict(double dt, double qa) {
    x += v * dt;
    final double dt2 = dt * dt;
    p00 += 2 * dt * p01 + dt2 * p11 + qa * dt2 * dt2 / 4;
    p01 += dt * p11 + qa * dt2 * dt / 2;
    p11 += qa * dt2;
  }

  void update(double z, double r) {
    final double s = p00 + r;
    final double k0 = p00 / s;
    final double k1 = p01 / s;
    final double inn = z - x;
    x += k0 * inn;
    v += k1 * inn;
    final double n00 = (1 - k0) * p00;
    final double n01 = (1 - k0) * p01;
    final double n11 = p11 - k1 * p01;
    p00 = n00;
    p01 = n01;
    p11 = n11;
  }
}

/// State [x, y, vx, vy]. Axis-separable, so x and y each carry a 2x2 covariance.
class BallKalman2D {
  /// Process noise: std-dev of acceleration (screen units / s^2). Covers bounce and drag.
  final double accelSigma;

  /// Measurement noise std-dev (screen fraction).
  final double measSigma;
  final _Axis _ax = _Axis();
  final _Axis _ay = _Axis();
  bool initialized = false;

  BallKalman2D({this.accelSigma = 6.0, this.measSigma = 0.012});

  double get x => _ax.x;
  double get y => _ay.x;
  double get vx => _ax.v;
  double get vy => _ay.v;
  double get _qa => accelSigma * accelSigma;
  double get _r => measSigma * measSigma;

  void init(double px, double py) {
    _ax.init(px, _r, 4.0);
    _ay.init(py, _r, 4.0);
    initialized = true;
  }

  /// Two-point initiation: position and velocity from two consecutive detections.
  void initWithVelocity(double px, double py, double vx, double vy, double dt) {
    final double vVar = 0.09 + 2 * _r / (dt * dt);
    _ax.init(px, _r, vVar);
    _ax.v = vx;
    _ay.init(py, _r, vVar);
    _ay.v = vy;
    initialized = true;
  }

  void predict(double dt) {
    _ax.predict(dt, _qa);
    _ay.predict(dt, _qa);
  }

  /// Squared Mahalanobis distance of a measurement to the predicted state (2 dof).
  double distance2(double zx, double zy, {double rScale = 1.0}) {
    final double r = _r * rScale;
    final double dx = zx - _ax.x;
    final double dy = zy - _ay.x;
    return dx * dx / (_ax.p00 + r) + dy * dy / (_ay.p00 + r);
  }

  void update(double zx, double zy, {double rScale = 1.0}) {
    final double r = _r * rScale;
    _ax.update(zx, r);
    _ay.update(zy, r);
  }
}

// ============================================================================
//  Track session + delivery analysis
// ============================================================================

class _Det {
  final double x;
  final double y;
  final double conf;
  const _Det(this.x, this.y, this.conf);
}

class _TrackSession {
  static const double startConf = 0.45;
  static const double trackConf = 0.25;
  static const int maxMiss = 3;
  static const double gate2 = 9.2; // chi-square, 2 dof, 99 %
  static const double maxJump = 0.30;

  final PitchCalibration cal;
  final BallKalman2D kf = BallKalman2D();
  final List<TrackedPoint> pts = <TrackedPoint>[];
  int misses = 0;
  int measured = 0;
  int gated = 0;
  double lastT = 0;
  bool active = false;

  _TrackSession(this.cal);

  _Det? _seed;
  double _seedT = 0;

  /// Returns true when the track is finished and should be analysed.
  bool step(double t, List<_Det> dets) {
    if (!active) {
      final _Det? sd = _seed;
      if (sd != null) {
        final double gap = t - _seedT;
        if (gap > 0.30) {
          _seed = null;
        } else if (gap > 0) {
          _Det? c;
          for (final _Det q in dets) {
            final double dist = sqrt(pow(q.x - sd.x, 2) + pow(q.y - sd.y, 2));
            if (q.conf >= trackConf &&
                dist >= 0.01 &&
                dist <= min(maxJump, 3.0 * gap) &&
                (c == null || q.conf > c.conf)) {
              c = q;
            }
          }
          if (c != null) {
            kf.initWithVelocity(c.x, c.y, (c.x - sd.x) / gap, (c.y - sd.y) / gap, gap);
            pts.add(TrackedPoint(sd.x, sd.y, _seedT, sd.conf));
            pts.add(TrackedPoint(c.x, c.y, t, c.conf));
            measured = 2;
            lastT = t;
            active = true;
            _seed = null;
            return false;
          }
        }
      }
      _Det? best;
      for (final _Det q in dets) {
        if (q.conf >= startConf && (best == null || q.conf > best.conf)) best = q;
      }
      if (best != null) {
        _seed = best;
        _seedT = t;
      }
      return false;
    }
    final double dt = t - lastT;
    if (dt <= 0) return false;
    if (dt > 0.30) return true;
    kf.predict(dt);
    _Det? pick;
    double bestCost = double.infinity;
    for (final _Det d in dets) {
      if (d.conf < trackConf) continue;
      final double dd = kf.distance2(d.x, d.y, rScale: 1.0 / max(d.conf, 0.3));
      if (dd >= gate2) continue;
      final double cost = dd - 2 * log(d.conf);
      if (cost < bestCost) {
        bestCost = cost;
        pick = d;
      }
    }
    if (pick != null && sqrt(pow(pick.x - kf.x, 2) + pow(pick.y - kf.y, 2)) > maxJump) {
      gated++;
      pick = null;
    }
    if (pick != null) {
      kf.update(pick.x, pick.y, rScale: 1.0 / max(pick.conf, 0.3));
      misses = 0;
      measured++;
      pts.add(TrackedPoint(kf.x, kf.y, t, pick.conf));
    } else {
      if (dets.isNotEmpty) gated++;
      misses++;
      if (misses > maxMiss) return true;
      pts.add(TrackedPoint(kf.x, kf.y, t, 0.0, predicted: true));
    }
    lastT = t;
    if (kf.y < cal.boxT - 0.12 ||
        kf.y > cal.boxB + 0.15 ||
        kf.x < cal.boxL - 0.15 ||
        kf.x > cal.boxR + 0.15) {
      return true;
    }
    return false;
  }
}

class _Analysis {
  final TrackedDelivery? delivery;
  final String reason;
  const _Analysis(this.delivery, this.reason);
}

_Analysis _analyze(List<TrackedPoint> raw, PitchCalibration cal,
    {int gated = 0, bool manual = false, double speedScale = 1.0}) {
  // Drop trailing predicted points: they carry no measurement.
  final List<TrackedPoint> pts = List<TrackedPoint>.of(raw);
  while (pts.isNotEmpty && pts.last.predicted) {
    pts.removeLast();
  }
  final int n = pts.length;
  final int measured = pts.where((TrackedPoint p) => !p.predicted).length;
  if (n < (manual ? 2 : 6) || measured < (manual ? 2 : 5)) {
    return const _Analysis(null, 'TOO FEW POINTS');
  }
  final double t0 = pts.first.tSec;
  final double t1 = pts.last.tSec;
  if (t1 - t0 < 0.05 || t1 - t0 > 2.6) return const _Analysis(null, 'BAD TIMING');

  // Orientation: the ball always travels toward the stumps.
  final bool stumpsAtBottom = pts.last.y >= pts.first.y;
  final List<GroundPoint> g = <GroundPoint>[
    for (final TrackedPoint p in pts)
      GroundPoint(cal.xOf(p.x), cal.zOf(p.y, stumpsAtBottom), p.tSec),
  ];
  final double span = (g.first.zM - g.last.zM).abs();
  if (!manual && span < 0.30 * cal.pitchM) return const _Analysis(null, 'PATH TOO SHORT');

  if (!manual) {
    int agree = 0;
    for (int i = 1; i < n; i++) {
      if ((g[i].zM - g[i - 1].zM) * (g.last.zM - g.first.zM) >= 0) agree++;
    }
    if (agree < (n - 1) * 0.85) return const _Analysis(null, 'ERRATIC MOTION');
  }

  // Bounce: largest sudden upward kick of the image-y velocity (ball lifts off the ground).
  int bi = -1;
  if (n >= 7) {
    double best = -0.20;
    for (int i = 2; i < n - 2; i++) {
      final double vb = (pts[i].y - pts[i - 2].y) / (pts[i].tSec - pts[i - 2].tSec);
      final double va = (pts[i + 2].y - pts[i].y) / (pts[i + 2].tSec - pts[i].tSec);
      final double dv = (va - vb) * (stumpsAtBottom ? 1.0 : -1.0);
      if (dv < best) {
        best = dv;
        bi = i;
      }
    }
  }

  // Speed from the pre-bounce part (release speed); fall back to the whole track.
  final int endIdx = bi >= 3 ? bi : n - 1;
  final double kmh = _fitSpeed(g, 0, endIdx, manual) * 3.6 * speedScale;
  final double avg = _fitSpeed(g, 0, n - 1, manual) * 3.6 * speedScale;
  if (kmh < 20) return const _Analysis(null, 'TOO SLOW');
  if (kmh > 175) return const _Analysis(null, 'TOO FAST (NOISE)');

  // Impact: extrapolate the last segment to the stump line.
  final GroundPoint last = g.last;
  double impX = last.xM;
  TrackedPoint impact = pts.last;
  if (last.zM > 0.2 && n >= 3) {
    final int a = max(0, n - 4);
    final double dt = last.tSec - g[a].tSec;
    if (dt > 1e-3) {
      final double vz = (last.zM - g[a].zM) / dt;
      final double vx = (last.xM - g[a].xM) / dt;
      if (vz < -0.5) {
        final double te = min(last.zM / -vz, 0.5);
        impX = last.xM + vx * te;
        final double zEnd = max(0.0, last.zM + vz * te);
        impact = TrackedPoint(cal.xScreenOf(impX), cal.yOfZ(zEnd, stumpsAtBottom),
            last.tSec + te, last.confidence);
      }
    }
  }

  final bool est = bi < 0;
  final int bIdx = est ? ((n - 1) * 0.55).round() : bi;
  final TrackedPoint bPt = pts[bIdx];
  final GroundPoint bG = g[bIdx];

  // Confidence = detection quality x coverage x straightness of the z(t) fit.
  double sumC = 0;
  for (final TrackedPoint p in pts) {
    if (!p.predicted) sumC += p.confidence;
  }
  final double meanC = sumC / measured;
  final double rmse = _fitRmse(g, 0, endIdx);
  if (!manual && rmse > 0.04 * cal.pitchM) return const _Analysis(null, 'NOISY TRACK');
  final double fit = 1 - (rmse / 0.8).clamp(0.0, 1.0).toDouble();
  final double cover = (measured / 10.0).clamp(0.0, 1.0).toDouble();
  double conf = meanC * (0.35 + 0.35 * cover + 0.30 * fit);
  conf *= 1.0 - min(0.3, gated * 0.05);
  if (est) conf *= 0.85;
  if (manual) conf = max(conf, 0.7);
  if (!manual && conf < 0.45) return const _Analysis(null, 'LOW CONFIDENCE');

  return _Analysis(
    TrackedDelivery(
      points: pts,
      ground: g,
      release: pts.first,
      bounce: bPt,
      impact: impact,
      bounceEstimated: est,
      releaseX: g.first.xM,
      releaseZ: g.first.zM,
      bounceX: bG.xM,
      bounceZ: bG.zM,
      impactX0: impX,
      speedKmh: (kmh * 10).round() / 10,
      avgKmh: (avg * 10).round() / 10,
      pitchM: cal.pitchM,
      confidence: conf.clamp(0.0, 1.0).toDouble(),
      measuredCount: measured,
      bridgedCount: n - measured,
      manual: manual,
    ),
    '',
  );
}

/// |dz/dt| in m/s over g[from..to] (least squares; two-point distance for manual marks).
double _fitSpeed(List<GroundPoint> g, int from, int to, bool manual) {
  final int n = to - from + 1;
  if (n < 2) return 0;
  if (manual || n < 3) {
    final GroundPoint a = g[from];
    final GroundPoint b = g[to];
    final double dt = b.tSec - a.tSec;
    if (dt <= 1e-6) return 0;
    return sqrt(pow(b.zM - a.zM, 2) + pow(b.xM - a.xM, 2)) / dt;
  }
  final double t0 = g[from].tSec;
  double sx = 0, sy = 0, sxx = 0, sxy = 0;
  for (int i = from; i <= to; i++) {
    final double x = g[i].tSec - t0;
    sx += x;
    sy += g[i].zM;
    sxx += x * x;
    sxy += x * g[i].zM;
  }
  final double den = n * sxx - sx * sx;
  if (den.abs() < 1e-9) return 0;
  return ((n * sxy - sx * sy) / den).abs();
}

double _fitRmse(List<GroundPoint> g, int from, int to) {
  final int n = to - from + 1;
  if (n < 3) return 0;
  final double t0 = g[from].tSec;
  double sx = 0, sy = 0, sxx = 0, sxy = 0;
  for (int i = from; i <= to; i++) {
    final double x = g[i].tSec - t0;
    sx += x;
    sy += g[i].zM;
    sxx += x * x;
    sxy += x * g[i].zM;
  }
  final double den = n * sxx - sx * sx;
  if (den.abs() < 1e-9) return 0;
  final double m = (n * sxy - sx * sy) / den;
  final double c = (sy - m * sx) / n;
  double e = 0;
  for (int i = from; i <= to; i++) {
    final double r = g[i].zM - (m * (g[i].tSec - t0) + c);
    e += r * r;
  }
  return sqrt(e / n);
}

// ============================================================================
//  BallTracker facade (main isolate)
// ============================================================================

class BallTracker {
  BallTracker({
    this.assetPath = 'assets/ball_detect.tflite',
    this.threads = 2,
    this.confThreshold = 0.30,
    this.minIntervalMs = 40,
  });

  final String assetPath;
  final int threads;
  final double confThreshold;
  final int minIntervalMs;

  /// Live state for the HUD (CALIBRATING / ARMED / TRACKING / LOCKED / REJECTED).
  final ValueNotifier<TrackerStatus> status =
      ValueNotifier<TrackerStatus>(const TrackerStatus(TrackerState.off, 'AI OFF'));

  /// Multiplier applied to the measured km/h (speed-gun trim, see settings).
  double speedScale = 1.0;

  /// Called once per accepted delivery (confidence >= 45 %).
  void Function(TrackedDelivery delivery)? onDelivery;

  bool get isModelLoaded => _ready;
  String get statusText => status.value.text;
  double get inferenceMs => _msEma;
  double get inferenceFps => _msEma <= 0 ? 0 : min(30.0, 1000.0 / max(_msEma, 1000.0 / 30.0));

  static const int _warmFrames = 8;

  Isolate? _iso;
  ReceivePort? _rx;
  SendPort? _tx;
  Completer<String?>? _readyC;
  bool _ready = false;
  bool _disposed = false;
  bool _busy = false;
  final Stopwatch _clock = Stopwatch()..start();
  int _lastSubmitUs = 0;
  int _frameId = 0;
  int _done = 0;
  double _msEma = 0;
  PitchCalibration? _cal;
  PitchCalibration? _flightCal;
  double _frameAspect = 4 / 3;
  double _flightAspect = 4 / 3;
  _TrackSession? _session;
  int _coolUntilUs = 0;
  int _holdUntilUs = 0;

  void _set(TrackerState s, String text, {double confidence = 0}) {
    if (_disposed) return;
    if (status.value.text == text && status.value.state == s) return;
    status.value = TrackerStatus(s, text, confidence: confidence);
  }

  /// Loads the model into a worker isolate. Never throws.
  Future<void> init() async {
    if (_ready || _disposed || _readyC != null) return;
    _set(TrackerState.loading, 'AI LOADING MODEL');
    Uint8List model;
    try {
      final ByteData bd = await rootBundle.load(assetPath);
      model = bd.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes);
    } catch (_) {
      _set(TrackerState.unavailable, 'AI MODEL MISSING · MOTION RADAR ACTIVE');
      return;
    }
    final Completer<String?> ready = Completer<String?>();
    _readyC = ready;
    try {
      final ReceivePort rx = ReceivePort();
      _rx = rx;
      rx.listen((dynamic m) {
        if (m is SendPort) {
          _tx = m;
          m.send(<String, dynamic>{
            'cmd': 'init',
            'model': TransferableTypedData.fromList(<TypedData>[model]),
            'threads': threads,
            'conf': confThreshold,
          });
        } else if (m is Map) {
          _onWorker(m, ready);
        }
      });
      _iso = await Isolate.spawn(_aiWorkerMain, rx.sendPort);
      final String? err = await ready.future.timeout(const Duration(seconds: 15),
          onTimeout: () => 'timeout');
      if (err != null) {
        await _teardown();
        _readyC = null;
        _set(TrackerState.unavailable, 'AI MODEL FAILED · MOTION RADAR ACTIVE');
        return;
      }
      _ready = true;
      _set(TrackerState.calibrating, 'AI CALIBRATING');
    } catch (_) {
      await _teardown();
      _readyC = null;
      _set(TrackerState.unavailable, 'AI UNAVAILABLE · MOTION RADAR ACTIVE');
    }
  }

  /// Set (or update) the pitch calibration. Cheap; call every frame if convenient.
  void configure(PitchCalibration cal) => _cal = cal;

  /// Drops any partial track (call while a delivery is already being shown).
  void reset() {
    _session = null;
  }

  /// Offers a camera frame. Returns true if it was sent to the AI (otherwise it was skipped).
  bool submit(CameraImage img) {
    if (!_ready || _disposed) return false;
    final PitchCalibration? cal = _cal;
    final SendPort? tx = _tx;
    if (cal == null || tx == null) return false;
    if (img.planes.length < 3) {
      _set(TrackerState.unavailable, 'AI NEEDS YUV420 · MOTION RADAR ACTIVE');
      return false;
    }
    final int nowUs = _clock.elapsedMicroseconds;
    if (_busy || nowUs - _lastSubmitUs < minIntervalMs * 1000) return false;
    _busy = true;
    _lastSubmitUs = nowUs;
    _frameAspect = img.width / img.height;
    _flightCal = cal;
    _flightAspect = _frameAspect;
    final p0 = img.planes[0];
    final p1 = img.planes[1];
    final p2 = img.planes[2];
    tx.send(<String, dynamic>{
      'cmd': 'frame',
      'id': ++_frameId,
      't': nowUs / 1000000.0,
      'w': img.width,
      'h': img.height,
      'roi': cal.roiFrame(_frameAspect),
      'y': TransferableTypedData.fromList(<TypedData>[p0.bytes]),
      'u': TransferableTypedData.fromList(<TypedData>[p1.bytes]),
      'v': TransferableTypedData.fromList(<TypedData>[p2.bytes]),
      'yRow': p0.bytesPerRow,
      'uRow': p1.bytesPerRow,
      'vRow': p2.bytesPerRow,
      'uPix': p1.bytesPerPixel ?? (p1.bytesPerRow >= img.width ? 2 : 1),
      'vPix': p2.bytesPerPixel ?? (p2.bytesPerRow >= img.width ? 2 : 1),
    });
    return true;
  }

  void _onWorker(Map m, Completer<String?> ready) {
    switch (m['type']) {
      case 'ready':
        if (!ready.isCompleted) ready.complete(null);
        break;
      case 'error':
        if (!ready.isCompleted) ready.complete('${m['msg']}');
        break;
      case 'det':
        _onDetections(m);
        break;
    }
  }

  void _onDetections(Map m) {
    _busy = false;
    if (_disposed) return;
    final PitchCalibration? cal = _flightCal;
    if (cal == null) return;
    final double t = (m['t'] as num).toDouble();
    final double ms = (m['ms'] as num).toDouble();
    if (ms > 0) _msEma = _msEma == 0 ? ms : _msEma * 0.8 + ms * 0.2;
    _done++;
    final int nowUs = _clock.elapsedMicroseconds;

    // Detections -> screen coordinates; keep ball-sized blobs inside the corridor.
    final List<dynamic> flat = m['dets'] as List<dynamic>;
    final List<_Det> dets = <_Det>[];
    for (int i = 0; i + 4 < flat.length; i += 5) {
      final double bw = (flat[i + 2] as num).toDouble();
      final double bh = (flat[i + 3] as num).toDouble();
      if (bw > 0.10 || bh > 0.10) continue;
      final double ar = bw / max(bh, 1e-6);
      if (ar > 3.5 || ar < 0.28) continue;
      final (double sx, double sy) = cal.frameToScreen(
          (flat[i] as num).toDouble(), (flat[i + 1] as num).toDouble(), _flightAspect);
      if (!cal.inCorridor(sx, sy)) continue;
      dets.add(_Det(sx, sy, (flat[i + 4] as num).toDouble()));
    }

    if (_done < _warmFrames) {
      _set(TrackerState.calibrating, 'AI CALIBRATING ${_done * 100 ~/ _warmFrames}%');
      return;
    }
    if (nowUs < _coolUntilUs) {
      _session = null;
      return;
    }
    _TrackSession? s = _session;
    if (s == null || s.cal != cal) {
      s = _TrackSession(cal);
      _session = s;
    }
    final bool finished = s.step(t, dets);
    if (finished) {
      _finish(s, nowUs);
      return;
    }
    if (s.active && s.measured >= 3) {
      _set(TrackerState.tracking, 'AI TRACKING · ${s.measured} PTS');
    } else if (nowUs > _holdUntilUs) {
      _set(TrackerState.armed, 'AI ARMED · ${inferenceFps.round()} FPS');
    }
  }

  void _finish(_TrackSession s, int nowUs) {
    _session = null;
    if (s.measured < 4) {
      if (nowUs > _holdUntilUs) _set(TrackerState.armed, 'AI ARMED · ${inferenceFps.round()} FPS');
      return;
    }
    final _Analysis a = _analyze(s.pts, s.cal, gated: s.gated, speedScale: speedScale);
    final TrackedDelivery? d = a.delivery;
    if (d == null) {
      _holdUntilUs = nowUs + 1200000;
      _set(TrackerState.rejected, 'AI REJECTED · ${a.reason}');
      return;
    }
    _coolUntilUs = nowUs + 1800000;
    _holdUntilUs = nowUs + 1500000;
    _set(TrackerState.locked,
        'AI LOCKED ${d.speedKmh.toStringAsFixed(1)} KM/H · ${(d.confidence * 100).round()}%',
        confidence: d.confidence);
    final void Function(TrackedDelivery)? cb = onDelivery;
    if (cb != null) cb(d);
  }

  /// Builds a delivery from human-marked points (video analysis). Positions are fractions of the
  /// displayed frame, mapped through the same pitch corridor as the live camera.
  static TrackedDelivery? fromMarks(
    PitchCalibration cal, {
    required MarkPoint release,
    MarkPoint? bounce,
    required MarkPoint impact,
  }) {
    final List<MarkPoint> m = <MarkPoint>[release, if (bounce != null) bounce, impact];
    final List<TrackedPoint> pts = <TrackedPoint>[
      for (final MarkPoint p in m) TrackedPoint(p.x, p.y, p.tSec, 0.9),
    ];
    final TrackedDelivery? d = _analyze(pts, cal, manual: true).delivery;
    if (d == null || bounce == null) return d;
    // Honour the human-marked bounce exactly.
    final int bi = 1;
    return TrackedDelivery(
      points: d.points,
      ground: d.ground,
      release: d.release,
      bounce: d.points[bi],
      impact: d.impact,
      bounceEstimated: false,
      releaseX: d.releaseX,
      releaseZ: d.releaseZ,
      bounceX: d.ground[bi].xM,
      bounceZ: d.ground[bi].zM,
      impactX0: d.impactX0,
      speedKmh: d.speedKmh,
      avgKmh: d.avgKmh,
      pitchM: d.pitchM,
      confidence: d.confidence,
      measuredCount: d.measuredCount,
      bridgedCount: d.bridgedCount,
      manual: true,
    );
  }

  Future<void> _teardown() async {
    _ready = false;
    _busy = false;
    try {
      _tx?.send(<String, dynamic>{'cmd': 'stop'});
    } catch (_) {}
    _iso?.kill(priority: Isolate.immediate);
    _iso = null;
    _rx?.close();
    _rx = null;
    _tx = null;
  }

  Future<void> dispose() async {
    _disposed = true;
    await _teardown();
    status.dispose();
  }
}

// ============================================================================
//  Worker isolate: ROI crop + YUV420->RGB + TFLite + YOLOv8 decode + NMS
// ============================================================================

void _aiWorkerMain(SendPort mainPort) {
  final ReceivePort rx = ReceivePort();
  mainPort.send(rx.sendPort);
  _Engine? eng;
  double conf = 0.3;
  rx.listen((dynamic msg) {
    if (msg is! Map) return;
    final dynamic cmd = msg['cmd'];
    if (cmd == 'init') {
      try {
        conf = (msg['conf'] as num).toDouble();
        eng = _Engine.create(msg['model'] as TransferableTypedData, msg['threads'] as int);
        mainPort.send(<String, dynamic>{'type': 'ready'});
      } catch (e) {
        mainPort.send(<String, dynamic>{'type': 'error', 'msg': '$e'});
      }
    } else if (cmd == 'frame') {
      final _Engine? e = eng;
      if (e == null) return;
      try {
        mainPort.send(e.run(msg, conf));
      } catch (_) {
        mainPort.send(<String, dynamic>{
          'type': 'det',
          'id': msg['id'],
          't': msg['t'],
          'ms': 0.0,
          'dets': <double>[],
        });
      }
    } else if (cmd == 'stop') {
      rx.close();
    }
  });
}

class _Engine {
  _Engine._(this._it, this.inH, this.inW, this.nchw, this.inKind, this.inScale, this.inZero,
      this.outShape, this.outKind, this.outScale, this.outZero) {
    final int n = inH * inW * 3;
    _rgb = Uint8List(n);
    _sx = Int32List(inW);
    _sy = Int32List(inH);
    if (inKind == 0) _inF = Float32List(n);
    if (inKind == 1) _inU = Uint8List(n);
    if (inKind == 2) {
      _inI = Int8List(n);
      _lut = Int8List(256);
      for (int v = 0; v < 256; v++) {
        final int q = (v / 255.0 / inScale + inZero).round();
        _lut[v] = q < -128 ? -128 : (q > 127 ? 127 : q);
      }
    }
    int elems = 1;
    for (final int d in outShape) {
      elems *= d;
    }
    _outElems = elems;
    _outBytes = Uint8List(elems * (outKind == 0 ? 4 : 1));
    _outF = Float32List(elems);
  }

  final dynamic _it;
  final int inH;
  final int inW;
  final bool nchw;
  final int inKind; // 0 float32, 1 uint8, 2 int8
  final double inScale;
  final int inZero;
  final List<int> outShape;
  final int outKind;
  final double outScale;
  final int outZero;

  late final Uint8List _rgb;
  late final Int32List _sx;
  late final Int32List _sy;
  Float32List? _inF;
  Uint8List? _inU;
  Int8List? _inI;
  Int8List _lut = Int8List(0);
  late final int _outElems;
  late final Uint8List _outBytes;
  late final Float32List _outF;
  double _scale = 1;
  double _padX = 0;
  double _padY = 0;

  static int _kind(String t) {
    final String k = t.toLowerCase();
    if (k.contains('uint8')) return 1;
    if (k.contains('int8')) return 2;
    return 0;
  }

  static _Engine create(TransferableTypedData model, int threads) {
    final Uint8List bytes = model.materialize().asUint8List();
    final dynamic opts = InterpreterOptions();
    try {
      opts.threads = threads;
    } catch (_) {}
    final dynamic it = Interpreter.fromBuffer(bytes, options: opts);
    final dynamic ti = it.getInputTensor(0);
    final List<int> ishape = List<int>.from(ti.shape as List);
    if (ishape.length != 4) throw StateError('unsupported input rank');
    final bool nchw = ishape[1] == 3 && ishape[3] != 3;
    final int inH = nchw ? ishape[2] : ishape[1];
    final int inW = nchw ? ishape[3] : ishape[2];
    final int ik = _kind('${ti.type}');
    double isc = 1 / 255.0;
    int izp = ik == 2 ? -128 : 0;
    try {
      final dynamic p = ti.params;
      final double s = (p.scale as num).toDouble();
      if (s > 0) {
        isc = s;
        izp = (p.zeroPoint as num).toInt();
      }
    } catch (_) {}
    final dynamic to = it.getOutputTensor(0);
    final List<int> oshape = List<int>.from(to.shape as List);
    final int ok = _kind('${to.type}');
    double osc = 1.0;
    int ozp = 0;
    try {
      final dynamic p = to.params;
      final double s = (p.scale as num).toDouble();
      if (s > 0) {
        osc = s;
        ozp = (p.zeroPoint as num).toInt();
      }
    } catch (_) {}
    return _Engine._(it, inH, inW, nchw, ik, isc, izp, oshape, ok, osc, ozp);
  }

  Map<String, dynamic> run(Map msg, double conf) {
    final Stopwatch sw = Stopwatch()..start();
    final int w = msg['w'] as int;
    final int h = msg['h'] as int;
    final List<dynamic> roi = msg['roi'] as List<dynamic>;
    final double rx0 = (roi[0] as num).toDouble() * w;
    final double ry0 = (roi[1] as num).toDouble() * h;
    final double rw = ((roi[2] as num).toDouble() - (roi[0] as num).toDouble()) * w;
    final double rh = ((roi[3] as num).toDouble() - (roi[1] as num).toDouble()) * h;
    final Uint8List yB = (msg['y'] as TransferableTypedData).materialize().asUint8List();
    final Uint8List uB = (msg['u'] as TransferableTypedData).materialize().asUint8List();
    final Uint8List vB = (msg['v'] as TransferableTypedData).materialize().asUint8List();
    _fill(yB, uB, vB, w, h, msg['yRow'] as int, msg['uRow'] as int, msg['vRow'] as int,
        msg['uPix'] as int, msg['vPix'] as int, rx0, ry0, rw, rh);
    _infer();
    final List<double> dets = _decode(rx0, ry0, w, h, conf);
    return <String, dynamic>{
      'type': 'det',
      'id': msg['id'],
      't': msg['t'],
      'ms': sw.elapsedMicroseconds / 1000.0,
      'dets': dets,
    };
  }

  /// ROI crop (letterboxed) + BT.601 YUV420 -> RGB -> input tensor.
  void _fill(Uint8List yB, Uint8List uB, Uint8List vB, int w, int h, int yRow, int uRow,
      int vRow, int uPix, int vPix, double rx0, double ry0, double rw, double rh) {
    _scale = min(inW / rw, inH / rh);
    final double dw = rw * _scale;
    final double dh = rh * _scale;
    _padX = (inW - dw) / 2;
    _padY = (inH - dh) / 2;
    for (int ox = 0; ox < inW; ox++) {
      final double c = ox + 0.5;
      _sx[ox] = (c < _padX || c > _padX + dw)
          ? -1
          : _clampI(((c - _padX) / _scale + rx0).floor(), 0, w - 1);
    }
    for (int oy = 0; oy < inH; oy++) {
      final double c = oy + 0.5;
      _sy[oy] = (c < _padY || c > _padY + dh)
          ? -1
          : _clampI(((c - _padY) / _scale + ry0).floor(), 0, h - 1);
    }
    final int yl = yB.length - 1;
    final int ul = uB.length - 1;
    final int vl = vB.length - 1;
    int o = 0;
    for (int oy = 0; oy < inH; oy++) {
      final int sy = _sy[oy];
      final int yRowOff = sy < 0 ? 0 : sy * yRow;
      final int cRow = sy < 0 ? 0 : (sy >> 1);
      for (int ox = 0; ox < inW; ox++) {
        final int sx = _sx[ox];
        int r = 114;
        int g = 114;
        int b = 114;
        if (sy >= 0 && sx >= 0) {
          int yi = yRowOff + sx;
          int ui = cRow * uRow + (sx >> 1) * uPix;
          int vi = cRow * vRow + (sx >> 1) * vPix;
          if (yi > yl) yi = yl;
          if (ui > ul) ui = ul;
          if (vi > vl) vi = vl;
          final int yy = yB[yi];
          final int uu = uB[ui] - 128;
          final int vv = vB[vi] - 128;
          r = yy + ((359 * vv) >> 8);
          g = yy - ((88 * uu + 183 * vv) >> 8);
          b = yy + ((454 * uu) >> 8);
          r = r < 0 ? 0 : (r > 255 ? 255 : r);
          g = g < 0 ? 0 : (g > 255 ? 255 : g);
          b = b < 0 ? 0 : (b > 255 ? 255 : b);
        }
        _rgb[o++] = r;
        _rgb[o++] = g;
        _rgb[o++] = b;
      }
    }
    final int plane = inH * inW;
    final int n = plane * 3;
    if (inKind == 0) {
      final Float32List f = _inF!;
      if (!nchw) {
        for (int i = 0; i < n; i++) {
          f[i] = _rgb[i] / 255.0;
        }
      } else {
        for (int p = 0; p < plane; p++) {
          f[p] = _rgb[p * 3] / 255.0;
          f[plane + p] = _rgb[p * 3 + 1] / 255.0;
          f[2 * plane + p] = _rgb[p * 3 + 2] / 255.0;
        }
      }
    } else if (inKind == 1) {
      final Uint8List u = _inU!;
      if (!nchw) {
        u.setAll(0, _rgb);
      } else {
        for (int p = 0; p < plane; p++) {
          u[p] = _rgb[p * 3];
          u[plane + p] = _rgb[p * 3 + 1];
          u[2 * plane + p] = _rgb[p * 3 + 2];
        }
      }
    } else {
      final Int8List q = _inI!;
      if (!nchw) {
        for (int i = 0; i < n; i++) {
          q[i] = _lut[_rgb[i]];
        }
      } else {
        for (int p = 0; p < plane; p++) {
          q[p] = _lut[_rgb[p * 3]];
          q[plane + p] = _lut[_rgb[p * 3 + 1]];
          q[2 * plane + p] = _lut[_rgb[p * 3 + 2]];
        }
      }
    }
  }

  void _infer() {
    final ByteBuffer inBuf = inKind == 0 ? _inF!.buffer : (inKind == 1 ? _inU!.buffer : _inI!.buffer);
    bool ok = false;
    try {
      _it.run(inBuf, _outBytes.buffer);
      ok = true;
    } catch (_) {}
    if (!ok) {
      final dynamic ti = _it.getInputTensor(0);
      ti.data = inBuf.asUint8List();
      _it.invoke();
      final Uint8List raw = _it.getOutputTensor(0).data as Uint8List;
      _outBytes.setAll(0, raw.length > _outBytes.length ? raw.sublist(0, _outBytes.length) : raw);
    }
    if (outKind == 0) {
      _outF.setAll(0, _outBytes.buffer.asFloat32List(0, _outElems));
    } else if (outKind == 1) {
      for (int i = 0; i < _outElems; i++) {
        _outF[i] = (_outBytes[i] - outZero) * outScale;
      }
    } else {
      final Int8List q = _outBytes.buffer.asInt8List(0, _outElems);
      for (int i = 0; i < _outElems; i++) {
        _outF[i] = (q[i] - outZero) * outScale;
      }
    }
  }

  /// YOLOv8 raw output [1, 4+nc, N] (or transposed) -> flat [cx,cy,w,h,conf]* in frame fractions.
  List<double> _decode(double rx0, double ry0, int w, int h, double conf) {
    final List<int> s = outShape;
    if (s.length < 2) return <double>[];
    final int a = s[s.length - 2];
    final int b = s[s.length - 1];
    final bool chFirst = a < b;
    final int ch = chFirst ? a : b;
    final int n = chFirst ? b : a;
    if (ch < 5) return <double>[];
    double at(int c, int i) => chFirst ? _outF[c * n + i] : _outF[i * ch + c];

    double maxCoord = 0;
    for (int i = 0; i < n; i++) {
      maxCoord = max(maxCoord, max(at(0, i), at(1, i)));
    }
    final bool pixels = maxCoord > 2.0;
    final List<List<double>> cand = <List<double>>[];
    for (int i = 0; i < n; i++) {
      double sc = 0;
      for (int c = 4; c < ch; c++) {
        final double v = at(c, i);
        if (v > sc) sc = v;
      }
      if (sc < conf) continue;
      double cx = at(0, i);
      double cy = at(1, i);
      double bw = at(2, i);
      double bh = at(3, i);
      if (!pixels) {
        cx *= inW;
        cy *= inH;
        bw *= inW;
        bh *= inH;
      }
      cand.add(<double>[
        ((cx - _padX) / _scale + rx0) / w,
        ((cy - _padY) / _scale + ry0) / h,
        bw / _scale / w,
        bh / _scale / h,
        sc,
      ]);
    }
    cand.sort((List<double> p, List<double> q) => q[4].compareTo(p[4]));
    final List<List<double>> keep = <List<double>>[];
    for (final List<double> c in cand) {
      if (keep.length >= 5) break;
      bool dup = false;
      for (final List<double> k in keep) {
        if (_iou(c, k) > 0.45) {
          dup = true;
          break;
        }
      }
      if (!dup) keep.add(c);
      if (cand.length > 60 && keep.length >= 5) break;
    }
    final List<double> flat = <double>[];
    for (final List<double> k in keep) {
      flat.addAll(k);
    }
    return flat;
  }

  static double _iou(List<double> p, List<double> q) {
    final double ax0 = p[0] - p[2] / 2, ax1 = p[0] + p[2] / 2;
    final double ay0 = p[1] - p[3] / 2, ay1 = p[1] + p[3] / 2;
    final double bx0 = q[0] - q[2] / 2, bx1 = q[0] + q[2] / 2;
    final double by0 = q[1] - q[3] / 2, by1 = q[1] + q[3] / 2;
    final double iw = min(ax1, bx1) - max(ax0, bx0);
    final double ih = min(ay1, by1) - max(ay0, by0);
    if (iw <= 0 || ih <= 0) return 0;
    final double inter = iw * ih;
    return inter / (p[2] * p[3] + q[2] * q[3] - inter);
  }
}

int _clampI(int v, int lo, int hi) => v < lo ? lo : (v > hi ? hi : v);
