// CricPrism - live cricket broadcast overlay, optical ball-speed radar,
// AI DRS and AI bowling coach. Single file. Packages: camera, flutter_tts.
import 'cloud/vision_mixer_sheet.dart';
import 'cloud/vision_mixer_cloud.dart';
import 'cloud/clip_upload_queue.dart';
import 'cloud/camera_node_bridge.dart';
import 'ai/match_report.dart';
import 'ai/voice_scorer.dart';
import 'package:speech_to_text/speech_to_text.dart' as stt;
import 'ai/match_brain.dart';
import 'dart:async';
import 'dart:io' show File;
import 'dart:math';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:image_picker/image_picker.dart' show ImagePicker, ImageSource, XFile;
import 'package:supabase_flutter/supabase_flutter.dart'
    show AuthException, AuthResponse, GoTrueClient, Session, Supabase, SupabaseClient, User, UserAttributes;
import 'package:video_player/video_player.dart' show VideoPlayer, VideoPlayerController;

import 'login_screen.dart' show SupabaseBoot;
import 'ball_tracker.dart';
import 'video_ai_tracker.dart';
import 'multi_cam_sync.dart';

List<CameraDescription> gCameras = <CameraDescription>[];

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations(<DeviceOrientation>[
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  try {
    gCameras = await availableCameras();
  } catch (_) {
    gCameras = <CameraDescription>[];
  }
  unawaited(Voice.init());
  runApp(const CricPrismApp());
}

// ============================================================================
//  Utilities, theme, voice
// ============================================================================

double clampD(double v, double lo, double hi) => v < lo ? lo : (v > hi ? hi : v);
int clampI(int v, int lo, int hi) => v < lo ? lo : (v > hi ? hi : v);
Color tint(Color c, double o) => c.withAlpha((clampD(o, 0, 1) * 255).round());

class Pal {
  static const Color cyan = Color(0xFF00E5FF);
  static const Color amber = Color(0xFFFFB300);
  static const Color red = Color(0xFFFF3B30);
  static const Color green = Color(0xFF30D158);
  static const Color purple = Color(0xFFB388FF);
  static const Color ink = Color(0xFFEAF6FF);
  static const Color dim = Color(0xFF8FA3B8);
  static const Color panel = Color(0xCC07101C);
}

TextStyle ts(double size,
    {Color color = Pal.ink, FontWeight w = FontWeight.w600, double ls = 0.3}) {
  return TextStyle(
      color: color, fontSize: size, fontWeight: w, letterSpacing: ls, height: 1.1);
}

BoxDecoration panelDeco({double radius = 12, Color? border}) {
  return BoxDecoration(
    color: Pal.panel,
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(color: border ?? tint(Pal.cyan, 0.28)),
  );
}

void drawText(Canvas c, String s, Offset o,
    {Color color = Colors.white,
    double size = 11,
    FontWeight weight = FontWeight.w700,
    TextAlign align = TextAlign.left,
    double letter = 0.6,
    double maxWidth = 400}) {
  final TextPainter tp = TextPainter(
    text: TextSpan(
      text: s,
      style: TextStyle(
          color: color, fontSize: size, fontWeight: weight, letterSpacing: letter),
    ),
    textDirection: TextDirection.ltr,
    textAlign: align,
  )..layout(maxWidth: maxWidth);
  Offset p = o;
  if (align == TextAlign.center) {
    p = Offset(o.dx - tp.width / 2, o.dy);
  } else if (align == TextAlign.right) {
    p = Offset(o.dx - tp.width, o.dy);
  }
  tp.paint(c, p);
}

class Voice {
  static FlutterTts? _tts;
  static bool ready = false;
  static bool enabled = true;

  static Future<void> init() async {
    try {
      final FlutterTts t = FlutterTts();
      try {
        await t.setLanguage('en-IN');
      } catch (_) {}
      await t.setSpeechRate(0.5);
      await t.setVolume(1.0);
      await t.setPitch(1.0);
      _tts = t;
      ready = true;
    } catch (_) {
      _tts = null;
      ready = false;
    }
  }

  static Future<void> say(String text) async {
    if (!enabled || !ready) return;
    final FlutterTts? t = _tts;
    if (t == null) return;
    try {
      await t.stop();
      await t.speak(text);
    } catch (_) {}
  }

  static Future<void> stop() async {
    final FlutterTts? t = _tts;
    if (t == null) return;
    try {
      await t.stop();
    } catch (_) {}
  }
}

// ============================================================================
//  Enums
// ============================================================================

enum AppMode { match, practice }

enum ViewAngle { frontOn, stumpCam, sideOn, aerial }

extension ViewAngleX on ViewAngle {
  String get label => switch (this) {
        ViewAngle.frontOn => 'Front-On Broadcast',
        ViewAngle.stumpCam => 'Stump Cam (Batter POV)',
        ViewAngle.sideOn => 'Side-On Biomechanics',
        ViewAngle.aerial => '2D Aerial Radar',
      };
  String get shortLabel => switch (this) {
        ViewAngle.frontOn => 'FRONT-ON',
        ViewAngle.stumpCam => 'STUMP CAM',
        ViewAngle.sideOn => 'SIDE-ON',
        ViewAngle.aerial => 'AERIAL',
      };
}

enum BallWear { brandNew, semiWorn, reverse, deteriorated }

extension BallWearX on BallWear {
  String get label => switch (this) {
        BallWear.brandNew => 'Brand New',
        BallWear.semiWorn => 'Semi-Worn',
        BallWear.reverse => 'Reverse Swing',
        BallWear.deteriorated => 'Deteriorated',
      };
}

enum PitchCond { greenSeamer, hardBouncy, dryDusty, cracked }

extension PitchCondX on PitchCond {
  String get label => switch (this) {
        PitchCond.greenSeamer => 'Green Seamer',
        PitchCond.hardBouncy => 'Hard & Bouncy',
        PitchCond.dryDusty => 'Dry & Dusty',
        PitchCond.cracked => 'Day 5 Cracked',
      };
}

enum PitchLength { yorker, full, good, shortPitch, bouncer }

extension PitchLengthX on PitchLength {
  String get label => switch (this) {
        PitchLength.yorker => 'YORKER',
        PitchLength.full => 'FULL LENGTH',
        PitchLength.good => 'GOOD LENGTH',
        PitchLength.shortPitch => 'SHORT PITCH',
        PitchLength.bouncer => 'BOUNCER',
      };
  String get speech => switch (this) {
        PitchLength.yorker => 'Yorker',
        PitchLength.full => 'Full length',
        PitchLength.good => 'Good length',
        PitchLength.shortPitch => 'Short pitch',
        PitchLength.bouncer => 'Bouncer',
      };
}

enum LineCorridor { outsideOff, stumps, downLeg }

extension LineCorridorX on LineCorridor {
  String get label => switch (this) {
        LineCorridor.outsideOff => 'OUTSIDE OFF',
        LineCorridor.stumps => 'STUMPS',
        LineCorridor.downLeg => 'DOWN LEG',
      };
  String get speech => switch (this) {
        LineCorridor.outsideOff => 'Outside off',
        LineCorridor.stumps => 'On the stumps',
        LineCorridor.downLeg => 'Down the leg side',
      };
}

enum Light { green, amber, red }

const List<String> kRoles = <String>[
  'Top Order Bat',
  'Spin Bowler',
  'Pace Bowler',
  'All-Rounder',
  'Wicketkeeper',
];

class Athlete {
  String name;
  String email;
  String role;
  int age;
  String? photoPath;
  bool isPro;
  final bool isGuest;
  Athlete({
    required this.name,
    required this.email,
    this.role = 'Pace Bowler',
    this.age = 18,
    this.photoPath,
    this.isPro = false,
    this.isGuest = false,
  });
  String get style => role;
}

String nameFromEmail(String e) {
  final String raw = e.split('@').first;
  if (raw.isEmpty) return 'Player';
  return raw[0].toUpperCase() + raw.substring(1);
}

/// Builds an [Athlete] from a Supabase user (profile stored in user metadata).
Athlete athleteFromUser(User u, {String? name, String? role, int? age, String? photo}) {
  final Map<String, dynamic> m = u.userMetadata ?? <String, dynamic>{};
  final String email = u.email ?? '';
  final dynamic mn = m['name'];
  final String nm = (mn is String && mn.trim().isNotEmpty)
      ? mn.trim()
      : ((name != null && name.trim().isNotEmpty) ? name.trim() : nameFromEmail(email));
  final dynamic mr = m['role'];
  final String rl = (mr is String && kRoles.contains(mr))
      ? mr
      : ((role != null && kRoles.contains(role)) ? role : kRoles[2]);
  final dynamic ma = m['age'];
  final int ag = ma is int ? ma : (age ?? 18);
  final dynamic mp = m['photo_path'];
  String? ph = photo;
  if (mp is String && mp.isNotEmpty && File(mp).existsSync()) ph = mp;
  return Athlete(
    name: nm,
    email: email,
    role: rl,
    age: clampI(ag, 5, 90),
    photoPath: ph,
    isPro: m['is_pro'] == true,
  );
}

Future<void> saveProfile(Athlete a) async {
  if (a.isGuest) return;
  final SupabaseClient? c = SupabaseBoot.client;
  if (c == null) return;
  try {
    await c.auth.updateUser(UserAttributes(data: <String, dynamic>{
      'name': a.name,
      'role': a.role,
      'age': a.age,
      'photo_path': a.photoPath,
      'is_pro': a.isPro,
    }));
  } catch (_) {}
}

Future<String?> pickPhotoPath() async {
  try {
    final XFile? f = await ImagePicker()
        .pickImage(source: ImageSource.gallery, maxWidth: 600, imageQuality: 85);
    return f?.path;
  } catch (_) {
    return null;
  }
}

Widget profileAvatar(String name, String? path, double r) {
  ImageProvider? img;
  if (path != null && path.isNotEmpty) {
    final File f = File(path);
    if (f.existsSync()) img = FileImage(f);
  }
  final String initials =
      name.split(' ').where((String s) => s.isNotEmpty).map((String s) => s[0]).take(2).join();
  return CircleAvatar(
    radius: r,
    backgroundColor: tint(Pal.cyan, 0.2),
    backgroundImage: img,
    child: img == null
        ? Text(initials.toUpperCase(), style: ts(r * 0.7, color: Pal.cyan, w: FontWeight.w900))
        : null,
  );
}

Widget roleDropdown(String value, ValueChanged<String> onChanged) {
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 10),
    decoration: BoxDecoration(
      color: tint(Colors.white, 0.06),
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: tint(Colors.white, 0.3)),
    ),
    child: DropdownButtonHideUnderline(
      child: DropdownButton<String>(
        value: value,
        isExpanded: true,
        dropdownColor: const Color(0xFF101B2C),
        style: ts(12),
        items: kRoles
            .map((String r) =>
                DropdownMenuItem<String>(value: r, child: Text(r, style: ts(12))))
            .toList(),
        onChanged: (String? v) {
          if (v != null) onChanged(v);
        },
      ),
    ),
  );
}

// ============================================================================
//  Optical motion radar (frame-difference ball speed)
// ============================================================================

class _Hit {
  final double t;
  final double x;
  final double y;
  final int color;
  const _Hit(this.t, this.x, this.y, this.color);
}

enum RadarState { warmup, armed, tracking, shake, rejected, locked }

/// Optical ball radar: luma frame-difference + YUV420 chroma colour gate +
/// blob-size gate + track-shape gate. Box coordinates are SCREEN fractions and
/// are mapped through the BoxFit.cover crop so the on-screen corridor matches
/// the analysed frame region.
class MotionRadar {
  static const int gw = 64;
  static const int gh = 36;
  static const double boxL = 0.34;
  static const double boxR = 0.66;
  static const double boxT = 0.14;
  static const double boxB = 0.72;
  static const int cRed = 1;
  static const int cNeon = 2;
  static const int cWhite = 4;
  static const int warmFrames = 10;

  double pitchM = 20.12;
  int threshold = 48;
  int colorMask = cRed | cNeon | cWhite;
  double screenAspect = 16 / 9;

  RadarState state = RadarState.warmup;
  String reason = '';
  String colorName = '';
  double confidence = 0;
  bool lumaOnly = false;

  final List<int> _bufA = List<int>.filled(gw * gh, 0);
  final List<int> _bufB = List<int>.filled(gw * gh, 0);
  bool _flip = false;
  bool _hasPrev = false;
  final List<_Hit> _track = <_Hit>[];
  final Stopwatch _sw = Stopwatch()..start();
  int _lastHitUs = 0;
  int _coolUntilUs = 0;
  int _showUntilUs = 0;
  int _warm = 0;
  int _outliers = 0;

  int get trackLen => _track.length;

  String get maskName {
    if (colorMask == (cRed | cNeon | cWhite)) return 'ANY BALL';
    final List<String> n = <String>[];
    if ((colorMask & cRed) != 0) n.add('RED');
    if ((colorMask & cNeon) != 0) n.add('NEON');
    if ((colorMask & cWhite) != 0) n.add('WHITE');
    return n.isEmpty ? 'NO COLOUR' : n.join('+');
  }

  String get statusText {
    switch (state) {
      case RadarState.warmup:
        return 'RADAR WARMING UP';
      case RadarState.armed:
        return lumaOnly ? 'ARMED · LUMA ONLY' : 'ARMED · $maskName';
      case RadarState.tracking:
        return 'TRACKING $colorName · ${_track.length} PTS';
      case RadarState.shake:
        return 'SHAKE · HOLD STEADY';
      case RadarState.rejected:
        return 'REJECTED · $reason';
      case RadarState.locked:
        return 'LOCKED';
    }
  }

  void reset() {
    _track.clear();
    _hasPrev = false;
    _warm = 0;
    _outliers = 0;
    if (state != RadarState.locked) state = RadarState.warmup;
  }

  /// YUV -> ball colour mask. u/v are 0..255 (128 = neutral).
  int _classify(int y, int u, int v) {
    final int du = u - 128;
    final int dv = v - 128;
    int m = 0;
    // Red cricket ball: strongly toward Cr. Skin tones sit at dv ~ 15..35 so they fail dv >= 40.
    if (dv >= 40 && dv >= 1.7 * (du < 0 ? -du : 0) && y >= 25 && y <= 210) m |= cRed;
    // Neon yellow-green: very low Cb, bright. Sunlit grass (du ~ -55) fails du <= -68.
    if (du <= -68 && dv >= -28 && dv <= 40 && y >= 120) m |= cNeon;
    // White: bright and achromatic.
    if (y >= 215 && du.abs() <= 12 && dv.abs() <= 12) m |= cWhite;
    return m;
  }

  /// Feed one camera frame. Returns km/h when a delivery has been measured.
  double? process(CameraImage img) {
    if (img.planes.isEmpty) return null;
    final p = img.planes[0];
    final int w = img.width;
    final int h = img.height;
    final int bpr = p.bytesPerRow;
    final bytes = p.bytes;
    if (w <= 0 || h <= 0 || bpr <= 0) return null;
    final int nowUs = _sw.elapsedMicroseconds;

    final List<int> cur = _flip ? _bufA : _bufB;
    final List<int> prev = _flip ? _bufB : _bufA;
    _flip = !_flip;

    // Luma grid: mean of 4 samples per cell (suppresses sensor noise).
    final double cw = w / gw;
    final double chh = h / gh;
    final double ox = max(1.0, cw / 4);
    final double oy = max(1.0, chh / 4);
    for (int gy = 0; gy < gh; gy++) {
      final double cy = (gy + 0.5) * chh;
      for (int gx = 0; gx < gw; gx++) {
        final double cx = (gx + 0.5) * cw;
        int sum = 0;
        int cnt = 0;
        for (int k = 0; k < 4; k++) {
          final int px = clampI((cx + ((k & 1) == 0 ? -ox : ox)).floor(), 0, w - 1);
          final int py = clampI((cy + ((k & 2) == 0 ? -oy : oy)).floor(), 0, h - 1);
          final int idx = py * bpr + px;
          if (idx < bytes.length) {
            sum += bytes[idx];
            cnt++;
          }
        }
        cur[gy * gw + gx] = cnt == 0 ? 0 : sum ~/ cnt;
      }
    }
    final bool hadPrev = _hasPrev;
    _hasPrev = true;
    if (!hadPrev) return null;
    if (_warm < warmFrames) {
      _warm++;
      state = RadarState.warmup;
      return null;
    }
    if (nowUs < _coolUntilUs) return null;

    // Chroma planes (Android YUV_420_888): plane1 = U, plane2 = V, each with its own strides.
    final bool hasUV = img.planes.length >= 3;
    final up = hasUV ? img.planes[1] : null;
    final vp = hasUV ? img.planes[2] : null;
    final int uPix = up == null ? 1 : (up.bytesPerPixel ?? (up.bytesPerRow >= w ? 2 : 1));
    final int vPix = vp == null ? 1 : (vp.bytesPerPixel ?? (vp.bytesPerRow >= w ? 2 : 1));
    lumaOnly = !hasUV;
    final int thr = hasUV ? threshold : threshold + 16;

    // Map frame fractions to screen fractions through the BoxFit.cover crop.
    final double fa = w / h;
    final double visX = fa > screenAspect ? screenAspect / fa : 1.0;
    final double visY = fa < screenAspect ? fa / screenAspect : 1.0;

    int total = 0;
    int boxChanged = 0;
    int n = 0;
    double sumX = 0;
    double sumY = 0;
    int minGx = gw;
    int maxGx = -1;
    int minGy = gh;
    int maxGy = -1;
    int vR = 0;
    int vN = 0;
    int vW = 0;
    for (int gy = 0; gy < gh; gy++) {
      final double sy = 0.5 + ((gy + 0.5) / gh - 0.5) / visY;
      for (int gx = 0; gx < gw; gx++) {
        final int i = gy * gw + gx;
        if ((cur[i] - prev[i]).abs() <= thr) continue;
        total++;
        final double sx = 0.5 + ((gx + 0.5) / gw - 0.5) / visX;
        if (sx < boxL || sx > boxR || sy < boxT || sy > boxB) continue;
        boxChanged++;
        int c = cRed | cNeon | cWhite;
        if (hasUV && up != null && vp != null) {
          final int px = ((gx + 0.5) * cw).floor();
          final int py = ((gy + 0.5) * chh).floor();
          final int ui = (py >> 1) * up.bytesPerRow + (px >> 1) * uPix;
          final int vi = (py >> 1) * vp.bytesPerRow + (px >> 1) * vPix;
          if (ui < 0 || vi < 0 || ui >= up.bytes.length || vi >= vp.bytes.length) continue;
          c = _classify(cur[i], up.bytes[ui], vp.bytes[vi]);
        }
        c &= colorMask;
        if (c == 0) continue;
        n++;
        sumX += sx;
        sumY += sy;
        if (gx < minGx) minGx = gx;
        if (gx > maxGx) maxGx = gx;
        if (gy < minGy) minGy = gy;
        if (gy > maxGy) maxGy = gy;
        if ((c & cRed) != 0) vR++;
        if ((c & cNeon) != 0) vN++;
        if ((c & cWhite) != 0) vW++;
      }
    }

    // Whole-scene change = camera shake / big body movement / exposure flicker.
    if (total > gw * gh * 0.08) {
      _track.clear();
      state = RadarState.shake;
      reason = 'SHAKE';
      _showUntilUs = nowUs + 600000;
      return null;
    }

    final bool blobOk = n >= 2 && n <= 16 && (maxGx - minGx) <= 7 && (maxGy - minGy) <= 7;
    if (blobOk) {
      int dom = cRed;
      int best = vR;
      if (vN > best) {
        dom = cNeon;
        best = vN;
      }
      if (vW > best) dom = cWhite;
      final _Hit hit = _Hit(nowUs / 1000000.0, sumX / n, sumY / n, dom);
      if (_track.isNotEmpty) {
        final _Hit last = _track.last;
        if (hit.t - last.t > 0.16) {
          final double? r = _evaluate(nowUs);
          _track.clear();
          if (r != null) {
            _coolUntilUs = nowUs + 1800000;
            return r;
          }
        } else if ((hit.y - last.y).abs() > 0.30 || (hit.x - last.x).abs() > 0.20) {
          _outliers++;
          if (_outliers > 2) {
            _track.clear();
            _outliers = 0;
          }
          return null;
        }
      }
      _outliers = 0;
      if (_track.isNotEmpty && hit.t - _track.first.t > 1.8) {
        _track.clear();
        reason = 'TOO SLOW / TOO LONG';
        state = RadarState.rejected;
        _showUntilUs = nowUs + 900000;
        return null;
      }
      _track.add(hit);
      _lastHitUs = nowUs;
      colorName = dom == cRed ? 'RED' : (dom == cNeon ? 'NEON' : 'WHITE');
      state = RadarState.tracking;
      return null;
    }

    if (_track.isEmpty && boxChanged >= 3) {
      reason = n == 0 ? 'NOT BALL COLOUR' : 'OBJECT TOO BIG';
      state = RadarState.rejected;
      _showUntilUs = nowUs + 700000;
    }
    if (_track.isNotEmpty && nowUs - _lastHitUs > 200000) {
      final double? r = _evaluate(nowUs);
      _track.clear();
      if (r != null) {
        _coolUntilUs = nowUs + 1800000;
        return r;
      }
      return null;
    }
    if (_track.isEmpty && nowUs > _showUntilUs) state = RadarState.armed;
    return null;
  }

  void _reject(String why, int nowUs) {
    reason = why;
    state = RadarState.rejected;
    _showUntilUs = nowUs + 1200000;
  }

  double? _evaluate(int nowUs) {
    final int n = _track.length;
    if (n < 3) return null;
    if (n < 5) {
      _reject('TRACK TOO SHORT', nowUs);
      return null;
    }
    final double t0 = _track.first.t;
    final double dyTotal = _track.last.y - _track.first.y;
    final double span = dyTotal.abs();
    if (span < 0.18) {
      _reject('PATH TOO SHORT', nowUs);
      return null;
    }
    double minX = 1, maxX = 0;
    int agree = 0;
    int rr = 0, rn = 0, rw = 0;
    double sx = 0, sy = 0, sxx = 0, sxy = 0, syy = 0;
    for (int i = 0; i < n; i++) {
      final _Hit h = _track[i];
      final double x = h.t - t0;
      sx += x;
      sy += h.y;
      sxx += x * x;
      sxy += x * h.y;
      syy += h.y * h.y;
      if (h.x < minX) minX = h.x;
      if (h.x > maxX) maxX = h.x;
      if (h.color == cRed) rr++;
      if (h.color == cNeon) rn++;
      if (h.color == cWhite) rw++;
      if (i > 0 && (h.y - _track[i - 1].y) * dyTotal >= 0) agree++;
    }
    if (agree < (n - 1) * 0.8) {
      _reject('ERRATIC MOTION', nowUs);
      return null;
    }
    if (maxX - minX > 0.22) {
      _reject('MOVING SIDEWAYS', nowUs);
      return null;
    }
    final double den = n * sxx - sx * sx;
    final double varY = n * syy - sy * sy;
    if (den.abs() < 1e-9 || varY <= 1e-9) return null;
    final double slope = (n * sxy - sx * sy) / den;
    final double r = (n * sxy - sx * sy) / sqrt(den * varY);
    if (r.abs() < 0.85) {
      _reject('NOT A STRAIGHT PATH', nowUs);
      return null;
    }
    final double kmh = slope.abs() / (boxB - boxT) * pitchM * 3.6;
    if (kmh < 20) {
      _reject('TOO SLOW', nowUs);
      return null;
    }
    if (kmh > 175) {
      _reject('TOO FAST (NOISE)', nowUs);
      return null;
    }
    final int top = max(rr, max(rn, rw));
    final double colorRatio = top / n;
    final double conf = (0.4 * clampD((r.abs() - 0.85) / 0.14, 0, 1) +
            0.3 * clampD(n / 10.0, 0, 1) +
            0.3 * clampD(span / 0.5, 0, 1)) *
        (0.7 + 0.3 * colorRatio);
    if (conf < 0.45) {
      _reject('LOW CONFIDENCE', nowUs);
      return null;
    }
    confidence = conf;
    colorName = top == rr ? 'RED' : (top == rn ? 'NEON' : 'WHITE');
    state = RadarState.locked;
    return (kmh * 10).round() / 10;
  }
}

// ============================================================================
//  3D math & camera rigs
// ============================================================================

class Vec3 {
  final double x;
  final double y;
  final double z;
  const Vec3(this.x, this.y, this.z);
  Vec3 operator -(Vec3 o) => Vec3(x - o.x, y - o.y, z - o.z);
  double dot(Vec3 o) => x * o.x + y * o.y + z * o.z;
  Vec3 cross(Vec3 o) => Vec3(y * o.z - z * o.y, z * o.x - x * o.z, x * o.y - y * o.x);
  double get len => sqrt(x * x + y * y + z * z);
  Vec3 norm() {
    final double l = len;
    return l == 0 ? this : Vec3(x / l, y / l, z / l);
  }
}

class Projected {
  final Offset o;
  final double s;
  const Projected(this.o, this.s);
}

class CameraRig {
  final Vec3 pos;
  final Vec3 target;
  final Vec3 up;
  final double vfov;
  final double gain;
  const CameraRig({
    required this.pos,
    required this.target,
    required this.up,
    required this.vfov,
    required this.gain,
  });

  static CameraRig forView(ViewAngle v, double len) {
    switch (v) {
      case ViewAngle.frontOn:
        return CameraRig(
            pos: Vec3(0, 4.4, len + 7),
            target: Vec3(0, 0, len * 0.2),
            up: const Vec3(0, 1, 0),
            vfov: 56,
            gain: 2.0);
      case ViewAngle.stumpCam:
        return CameraRig(
            pos: const Vec3(0, 0.75, -2.2),
            target: Vec3(0, 1.2, len * 0.6),
            up: const Vec3(0, 1, 0),
            vfov: 50,
            gain: 1.6);
      case ViewAngle.sideOn:
        return CameraRig(
            pos: Vec3(26, 1.8, len / 2),
            target: Vec3(0, 1.8, len / 2),
            up: const Vec3(0, 1, 0),
            vfov: 27,
            gain: 1.0);
      case ViewAngle.aerial:
        return CameraRig(
            pos: Vec3(0, 34, len / 2),
            target: Vec3(0, 0, len / 2),
            up: const Vec3(-1, 0, 0),
            vfov: 21,
            gain: 3.0);
    }
  }

  Projected? project(Vec3 w, Size size) {
    final Vec3 p = Vec3(w.x * gain, w.y, w.z);
    final Vec3 f = (target - pos).norm();
    final Vec3 r = f.cross(up).norm();
    final Vec3 u = r.cross(f);
    final Vec3 d = p - pos;
    final double zc = d.dot(f);
    if (zc < 0.35) return null;
    final double focal = size.height * 0.5 / tan(vfov * pi / 360.0);
    final double sx = size.width * 0.5 + d.dot(r) / zc * focal;
    final double sy = size.height * 0.5 - d.dot(u) / zc * focal;
    return Projected(Offset(sx, sy), focal / zc);
  }
}

// ============================================================================
//  Physics, coaching, DRS
// ============================================================================

class BallOutcome {
  final int runs;
  final bool wicket;
  final bool wide;
  final bool noBall;
  const BallOutcome(
      {this.runs = 0, this.wicket = false, this.wide = false, this.noBall = false});
  static const BallOutcome wicketBall = BallOutcome(wicket: true);
  static const BallOutcome wideBall = BallOutcome(wide: true);
  static const BallOutcome noBallDelivery = BallOutcome(noBall: true);
}

class CoachResult {
  final int score;
  final String tip;
  const CoachResult(this.score, this.tip);
}

class Delivery {
  final int id;
  final double speed;
  final double pitchSpeed;
  final PitchLength length;
  final LineCorridor line;
  final double bounceZ;
  final double bounceX;
  final double releaseX;
  final double releaseY;
  final double swingDeg;
  final double swingM;
  final double swingExp;
  final double seamMm;
  final double seamM;
  final double slopeM;
  final double finalX;
  final double finalY;
  final double impactX;
  final bool hitsStumps;
  final BallWear wear;
  final PitchCond pitchCond;
  final int coach;
  final String tip;
  final bool hasEdge;
  final double edgeAt;
  final String wicketKind;
  final double pitchM;
  final bool measured;
  String outcome = '-';
  double? shotAngle;
  int runs = 0;

  /// Real AI-tracked geometry (null for simulated / radar-only deliveries).
  TrackedDelivery? ai;

  Delivery({
    required this.id,
    required this.speed,
    required this.pitchSpeed,
    required this.length,
    required this.line,
    required this.bounceZ,
    required this.bounceX,
    required this.releaseX,
    required this.releaseY,
    required this.swingDeg,
    required this.swingM,
    required this.swingExp,
    required this.seamMm,
    required this.seamM,
    required this.slopeM,
    required this.finalX,
    required this.finalY,
    required this.impactX,
    required this.hitsStumps,
    required this.wear,
    required this.pitchCond,
    required this.coach,
    required this.tip,
    required this.hasEdge,
    required this.edgeAt,
    required this.wicketKind,
    required this.pitchM,
    required this.measured,
  });

  double get releaseZ => pitchM - 1.0;
  double get bounceFrac =>
      TrajectoryPath.pre / (TrajectoryPath.pre + TrajectoryPath.post);
  String get swingLabel =>
      '${swingDeg.abs().toStringAsFixed(1)}° ${swingDeg >= 0 ? 'AWAY' : 'IN'}${wear == BallWear.reverse ? ' REV' : ''}';
  String get seamLabel => '${seamMm.abs().round()} mm';
}

class CoachEngine {
  static CoachResult evaluate({
    required double speed,
    required double target,
    required double zb,
    required double xb,
    required bool hits,
  }) {
    final double speedS = 30 * (1 - clampD((speed - target).abs() / 22, 0, 1));
    final double lineS = 35 * (1 - clampD((xb - 0.10).abs() / 0.6, 0, 1));
    final double goodL = 35 * (1 - clampD((zb - 5.4).abs() / 4.0, 0, 1));
    final double yorkL = 34 * (1 - clampD((zb - 0.9).abs() / 1.5, 0, 1));
    final double lenS = max(goodL, yorkL);
    int total = (speedS + lineS + lenS).round();
    if (hits) total += 4;
    total = clampI(total, 5, 100);

    final double lossSpeed = 30 - speedS;
    final double lossLine = 35 - lineS;
    final double lossLen = 35 - lenS;
    String tip;
    if (total >= 88) {
      tip = 'Elite delivery - repeat this action: tall wrist, quick arm, balanced finish.';
    } else if (lossLine >= lossSpeed && lossLine >= lossLen) {
      if (xb > 0.4) {
        tip = 'Too wide - align the front foot to the target, keep your head still and eyes level.';
      } else if (xb < -0.1) {
        tip = 'Drifting to leg - point the front arm at the target and avoid falling across the body.';
      } else {
        tip = 'Tighten your line - lock your eyes on off stump and keep the wrist behind the seam.';
      }
    } else if (lossLen >= lossSpeed) {
      if (zb > 6.2) {
        tip = 'Too short - keep the wrist upright, get the chest over the front knee and release later.';
      } else if (zb < 2.0) {
        tip = 'Yorker length - keep the wrist behind the ball and attack the base of the stumps.';
      } else if (zb < 4.0) {
        tip = 'Slightly full - release a touch earlier and hit the deck for a good length.';
      } else {
        tip = 'Good area - shape the seam upright and stay tall through the crease.';
      }
    } else if (speed < target) {
      tip = 'Pace is down - drive off the back leg and brace a firm front knee for extra speed.';
    } else {
      tip = 'Over-powering - smooth the run-up rhythm slightly to keep control of seam and line.';
    }
    return CoachResult(total, tip);
  }
}

class PhysicsEngine {
  static PitchLength classifyLength(double zbN) {
    if (zbN < 2.0) return PitchLength.yorker;
    if (zbN < 4.0) return PitchLength.full;
    if (zbN < 6.0) return PitchLength.good;
    if (zbN < 8.0) return PitchLength.shortPitch;
    return PitchLength.bouncer;
  }

  static LineCorridor classifyLine(double xb) {
    if (xb > 0.15) return LineCorridor.outsideOff;
    if (xb < -0.15) return LineCorridor.downLeg;
    return LineCorridor.stumps;
  }

  /// Builds a delivery from AI-tracked geometry: speed, bounce point, line, swing and the
  /// stump-line crossing are measured. Heights stay modelled (single camera cannot see them).
  static Delivery fromTracked({
    required int id,
    required BallWear wear,
    required PitchCond pitch,
    required double target,
    required double pitchM,
    required TrackedDelivery td,
  }) {
    final double k = pitchM / 20.12;
    final double speed = clampD(td.speedKmh, 20, 175);
    final double rz = pitchM - 1.0;
    final double zb = clampD(td.bounceZ, 0.4, max(0.5, rz - 1.0));
    final double zbN = zb / k;
    final double xb = clampD(td.bounceX, -1.4, 1.4);
    final double xr = clampD(td.releaseX, -1.4, 1.4);
    final double swingExp = switch (wear) {
      BallWear.brandNew => 1.8,
      BallWear.semiWorn => 2.2,
      BallWear.reverse => 3.6,
      BallWear.deteriorated => 2.5,
    };
    final double flight = max(0.5, rz - zb);
    double swingM = 0;
    final double? xm = td.xAtZ((rz + zb) / 2);
    if (xm != null) {
      final double den = pow(0.5, swingExp).toDouble() - 0.5;
      swingM = clampD((xm - (xr + xb) / 2) / den, -0.6, 0.6);
    }
    final double swingDeg = atan(swingM / (0.5 * flight)) * 180 / pi;
    final double finalX = clampD(td.impactX0, -1.6, 1.6);
    final double dev = finalX - xb;
    final double slopeM = clampD(dev * 0.65, -0.6, 0.6);
    final double seamM = dev * 0.35;
    final double dropBase = switch (pitch) {
      PitchCond.greenSeamer => 0.082,
      PitchCond.hardBouncy => 0.072,
      PitchCond.dryDusty => 0.104,
      PitchCond.cracked => 0.095,
    };
    double bf = switch (pitch) {
      PitchCond.hardBouncy => 1.22,
      PitchCond.greenSeamer => 1.0,
      PitchCond.dryDusty => 0.8,
      PitchCond.cracked => 0.9,
    };
    bf *= switch (wear) {
      BallWear.brandNew => 1.05,
      BallWear.semiWorn => 1.0,
      BallWear.reverse => 0.97,
      BallWear.deteriorated => 0.9,
    };
    final double finalY = clampD((0.05 + zbN * 0.105) * bf, 0.04, 2.3);
    final bool hits = finalX.abs() <= 0.1143 && finalY <= 0.711;
    final double impactX =
        td.xAtZ(1.2) ?? (zb > 1.2 ? xb + (finalX - xb) * ((zb - 1.2) / zb) : xb);
    final CoachResult coach =
        CoachEngine.evaluate(speed: speed, target: target, zb: zbN, xb: xb, hits: hits);
    final Delivery d = Delivery(
      id: id,
      speed: speed,
      pitchSpeed: speed * (1 - dropBase),
      length: classifyLength(zbN),
      line: classifyLine(xb),
      bounceZ: zb,
      bounceX: xb,
      releaseX: xr,
      releaseY: 2.1,
      swingDeg: swingDeg,
      swingM: swingM,
      swingExp: swingExp,
      seamMm: seamM * 1000 / 2.2,
      seamM: seamM,
      slopeM: slopeM,
      finalX: finalX,
      finalY: finalY,
      impactX: impactX,
      hitsStumps: hits,
      wear: wear,
      pitchCond: pitch,
      coach: coach.score,
      tip: coach.tip,
      hasEdge: false,
      edgeAt: 0.5,
      wicketKind: '',
      pitchM: pitchM,
      measured: true,
    );
    d.ai = td;
    return d;
  }

  static Delivery generate({
    required Random rnd,
    required int id,
    required BallWear wear,
    required PitchCond pitch,
    required double target,
    required double pitchM,
    double? speedOverride,
    BallOutcome? outcome,
  }) {
    String kind = '';
    bool needHit = false;
    if (outcome != null && outcome.wicket) {
      final double r = rnd.nextDouble();
      kind = r < 0.35 ? 'BOWLED' : (r < 0.60 ? 'LBW' : 'CAUGHT');
      needHit = kind != 'CAUGHT';
    }
    Delivery? best;
    for (int i = 0; i < 80; i++) {
      final Delivery d = _sample(
          rnd, id, wear, pitch, target, pitchM, speedOverride, needHit, kind, outcome);
      best = d;
      if (!needHit || d.hitsStumps) return d;
    }
    return best!;
  }

  static Delivery _sample(Random rnd, int id, BallWear wear, PitchCond pitch,
      double target, double pitchM, double? speedOverride, bool biasStumps,
      String kind, BallOutcome? outcome) {
    double gauss() =>
        (rnd.nextDouble() + rnd.nextDouble() + rnd.nextDouble() - 1.5) / 1.5;
    final double k = pitchM / 20.12;

    final double speed = speedOverride ??
        ((clampD(target + gauss() * 9, 115, 152) * 10).round() / 10);

    final double dropBase = switch (pitch) {
      PitchCond.greenSeamer => 0.082,
      PitchCond.hardBouncy => 0.072,
      PitchCond.dryDusty => 0.104,
      PitchCond.cracked => 0.095,
    };
    final double drop = dropBase + (rnd.nextDouble() - 0.5) * 0.016;
    final double pitchSpeed = speed * (1 - drop);

    // Length in "standard pitch" metres, scaled to the calibrated pitch later.
    double zbN;
    if (biasStumps) {
      zbN = 0.8 + rnd.nextDouble() * 4.8;
    } else {
      final double r = rnd.nextDouble();
      if (r < 0.10) {
        zbN = 0.5 + rnd.nextDouble() * 1.5;
      } else if (r < 0.28) {
        zbN = 2.0 + rnd.nextDouble() * 2.0;
      } else if (r < 0.68) {
        zbN = 4.0 + rnd.nextDouble() * 2.0;
      } else if (r < 0.88) {
        zbN = 6.0 + rnd.nextDouble() * 2.0;
      } else {
        zbN = 8.0 + rnd.nextDouble() * 2.4;
      }
    }
    final double zb = zbN * k;
    final double rz = pitchM - 1.0;

    final double xr = -0.1 + rnd.nextDouble() * 0.5;
    final double yr = 2.0 + rnd.nextDouble() * 0.28;
    final double xb = biasStumps
        ? clampD(gauss() * 0.14, -0.25, 0.25)
        : clampD(0.10 + gauss() * 0.40, -0.9, 1.0);

    final double maxSw = switch (wear) {
      BallWear.brandNew => 2.6,
      BallWear.semiWorn => 1.7,
      BallWear.reverse => 3.4,
      BallWear.deteriorated => 0.7,
    };
    final double swingExp = switch (wear) {
      BallWear.brandNew => 1.8,
      BallWear.semiWorn => 2.2,
      BallWear.reverse => 3.6,
      BallWear.deteriorated => 2.5,
    };
    final double sign = rnd.nextBool() ? 1.0 : -1.0;
    final double swingDeg = sign * maxSw * (0.35 + 0.65 * rnd.nextDouble());
    final double flight = max(0.5, rz - zb);
    final double swingM = flight * tan(swingDeg * pi / 180.0) * 0.5;

    final (double, double) seamRange = switch (pitch) {
      PitchCond.greenSeamer => (16.0, 48.0),
      PitchCond.hardBouncy => (7.0, 22.0),
      PitchCond.dryDusty => (3.0, 14.0),
      PitchCond.cracked => (8.0, 56.0),
    };
    final double seamBase =
        seamRange.$1 + rnd.nextDouble() * (seamRange.$2 - seamRange.$1);
    final double seamWear = switch (wear) {
      BallWear.brandNew => 1.2,
      BallWear.semiWorn => 1.0,
      BallWear.reverse => 0.9,
      BallWear.deteriorated => 0.65,
    };
    final double seamMm = seamBase * seamWear * (rnd.nextBool() ? 1.0 : -1.0);
    final double seamM = seamMm / 1000.0 * 2.2; // 2.2x visual gain for legibility

    final double slopeM = clampD((xb - xr) / max(0.5, rz - zb) * zb * 0.9, -0.6, 0.6);

    double bf = switch (pitch) {
      PitchCond.hardBouncy => 1.22,
      PitchCond.greenSeamer => 1.0,
      PitchCond.dryDusty => 0.8,
      PitchCond.cracked => 0.72 + rnd.nextDouble() * 0.6,
    };
    bf *= switch (wear) {
      BallWear.brandNew => 1.05,
      BallWear.semiWorn => 1.0,
      BallWear.reverse => 0.97,
      BallWear.deteriorated => 0.9,
    };
    final double finalY =
        clampD((0.05 + zbN * 0.105) * bf * (0.92 + rnd.nextDouble() * 0.16), 0.04, 2.3);
    final double finalX = xb + slopeM + seamM;
    final bool hits = finalX.abs() <= 0.1143 && finalY <= 0.711;
    final double impactX = zb > 1.2 ? xb + (finalX - xb) * ((zb - 1.2) / zb) : xb;

    String wk = kind;
    if (wk != '' && wk != 'CAUGHT' && !hits) wk = 'CAUGHT';

    bool hasEdge = false;
    if (outcome != null) {
      if (wk == 'CAUGHT') {
        hasEdge = true;
      } else if (!outcome.wicket &&
          !outcome.wide &&
          outcome.runs > 0 &&
          rnd.nextDouble() < 0.15) {
        hasEdge = true;
      }
    } else {
      hasEdge = rnd.nextDouble() < 0.08;
    }

    final CoachResult coach =
        CoachEngine.evaluate(speed: speed, target: target, zb: zbN, xb: xb, hits: hits);

    return Delivery(
      id: id,
      speed: speed,
      pitchSpeed: pitchSpeed,
      length: classifyLength(zbN),
      line: classifyLine(xb),
      bounceZ: zb,
      bounceX: xb,
      releaseX: xr,
      releaseY: yr,
      swingDeg: swingDeg,
      swingM: swingM,
      swingExp: swingExp,
      seamMm: seamMm,
      seamM: seamM,
      slopeM: slopeM,
      finalX: finalX,
      finalY: finalY,
      impactX: impactX,
      hitsStumps: hits,
      wear: wear,
      pitchCond: pitch,
      coach: coach.score,
      tip: coach.tip,
      hasEdge: hasEdge,
      edgeAt: 0.42 + rnd.nextDouble() * 0.18,
      wicketKind: wk,
      pitchM: pitchM,
      measured: speedOverride != null,
    );
  }
}

class TrajectoryPath {
  static const int pre = 46;
  static const int post = 30;
  final List<Vec3> pts;
  const TrajectoryPath(this.pts);
  int get bounceIndex => pre;

  factory TrajectoryPath.build(Delivery d) {
    final List<Vec3> pts = <Vec3>[];
    final double zr = d.releaseZ;
    final double xAim = d.bounceX - d.swingM;
    for (int i = 0; i <= pre; i++) {
      final double s = i / pre;
      final double z = zr + (d.bounceZ - zr) * s;
      final double y = d.releaseY * (1 - pow(s, 1.7));
      double x =
          d.releaseX + (xAim - d.releaseX) * s + d.swingM * pow(s, d.swingExp);
      final TrackedDelivery? ai = d.ai;
      if (ai != null) {
        final double? mx = ai.xAtZ(z);
        if (mx != null) x = clampD(mx, -2.5, 2.5);
      }
      pts.add(Vec3(x, y, z));
    }
    for (int i = 1; i <= post; i++) {
      final double s = i / post;
      final double z = d.bounceZ * (1 - s);
      final double y = d.finalY * (1 - pow(1 - s, 1.8));
      double x = d.bounceX + d.slopeM * s + d.seamM * (1 - (1 - s) * (1 - s));
      final TrackedDelivery? ai = d.ai;
      if (ai != null) {
        final double? mx = ai.xAtZ(z);
        if (mx != null) x = clampD(mx, -2.5, 2.5);
      }
      pts.add(Vec3(x, y, z));
    }
    return TrajectoryPath(pts);
  }
}

class DrsResult {
  final Light pitching;
  final Light impact;
  final Light wickets;
  final String pitchingText;
  final String impactText;
  final String wicketsText;
  final String verdict;
  final Color verdictColor;
  final String speech;
  const DrsResult({
    required this.pitching,
    required this.impact,
    required this.wickets,
    required this.pitchingText,
    required this.impactText,
    required this.wicketsText,
    required this.verdict,
    required this.verdictColor,
    required this.speech,
  });
}

class DrsEngine {
  static DrsResult evaluate(Delivery d) {
    Light pL;
    String pT;
    if (d.bounceX < -0.14) {
      pL = Light.red;
      pT = 'OUTSIDE LEG';
    } else if (d.bounceX < -0.10) {
      pL = Light.amber;
      pT = "UMPIRE'S CALL";
    } else {
      pL = Light.green;
      pT = d.bounceX > 0.114 ? 'OUTSIDE OFF' : 'IN LINE';
    }

    Light iL;
    String iT;
    final double ix = d.impactX.abs();
    if (ix <= 0.114) {
      iL = Light.green;
      iT = 'IN LINE';
    } else if (ix <= 0.15) {
      iL = Light.amber;
      iT = "UMPIRE'S CALL";
    } else {
      iL = Light.red;
      iT = d.impactX > 0 ? 'OUTSIDE OFF' : 'OUTSIDE LEG';
    }

    Light wL;
    String wT;
    if (d.finalX.abs() <= 0.1143 && d.finalY <= 0.711) {
      wL = Light.green;
      wT = 'HITTING';
    } else if (d.finalX.abs() <= 0.15 && d.finalY <= 0.76) {
      wL = Light.amber;
      wT = "UMPIRE'S CALL";
    } else {
      wL = Light.red;
      wT = d.finalY > 0.711 ? 'GOING OVER' : 'MISSING';
    }

    String verdict;
    Color vc;
    if (d.hasEdge) {
      if (d.wicketKind == 'CAUGHT') {
        verdict = 'OUT - CAUGHT BEHIND (EDGE)';
        vc = Pal.red;
      } else {
        verdict = 'NOT OUT - BAT INVOLVED, LBW VOID';
        vc = Pal.green;
      }
    } else if (pL == Light.red || iL == Light.red || wL == Light.red) {
      verdict = 'NOT OUT';
      vc = Pal.green;
    } else if (pL == Light.amber || iL == Light.amber || wL == Light.amber) {
      verdict = "UMPIRE'S CALL - ON-FIELD DECISION STANDS";
      vc = Pal.amber;
    } else {
      verdict = 'OUT - LBW';
      vc = Pal.red;
    }

    final String spoken = verdict.replaceAll('LBW', 'L B W').replaceAll(' - ', ', ');
    final String speech =
        'D R S review. Pitching, $pT. Impact, $iT. Wickets, $wT. Decision: $spoken.';
    return DrsResult(
      pitching: pL,
      impact: iL,
      wickets: wL,
      pitchingText: pT,
      impactText: iT,
      wicketsText: wT,
      verdict: verdict,
      verdictColor: vc,
      speech: speech,
    );
  }
}

// ============================================================================
//  Scoring models
// ============================================================================

/// One team: 11 players in batting order, Captain / Keeper / Bowler flags.
class Squad {
  String name;
  final List<String> players;
  final List<bool> bowler;
  int cap;
  int wk;
  Squad(this.name, List<String> p,
      {this.cap = 0, this.wk = 1, List<int> bowlers = const <int>[]})
      : players = List<String>.of(p),
        bowler = List<bool>.generate(p.length, (int i) => bowlers.contains(i));

  String tag(int i) {
    final bool c = cap == i;
    final bool w = wk == i;
    if (c && w) return ' (C/WK)';
    if (c) return ' (C)';
    if (w) return ' (WK)';
    return '';
  }

  String label(int i) => '${players[i]}${tag(i)}';

  /// Indices of the bowling attack (never empty).
  List<int> get bowlerIdx {
    final List<int> r = <int>[];
    for (int i = 0; i < bowler.length; i++) {
      if (bowler[i]) r.add(i);
    }
    if (r.isEmpty) r.add(players.length - 1);
    return r;
  }
}

String stripTag(String s) => s.replaceAll(RegExp(r'\s*\((C|WK|C/WK)\)'), '').trim();

String tagOf(String s) {
  final RegExpMatch? m = RegExp(r'\((C|WK|C/WK)\)').firstMatch(s);
  return m == null ? '' : m.group(1)!;
}

class _SquadDraft {
  int cap;
  int wk;
  final List<bool> bowler;
  _SquadDraft(Squad s)
      : cap = s.cap,
        wk = s.wk,
        bowler = List<bool>.of(s.bowler);
}

class Batter {
  String name;
  int runs = 0;
  int balls = 0;
  int fours = 0;
  int sixes = 0;
  bool out = false;
  bool fifty = false;
  bool hundred = false;
  Batter(this.name);
  double get sr => balls == 0 ? 0.0 : runs * 100.0 / balls;
}

class Bowler {
  String name;
  int legalBalls = 0;
  int runs = 0;
  int wickets = 0;
  bool fiveW = false;
  Bowler(this.name);
  String get overs => '${legalBalls ~/ 6}.${legalBalls % 6}';
  double get eco => legalBalls == 0 ? 0.0 : runs * 6.0 / legalBalls;
}

class BallDot {
  final String label;
  final Color color;
  const BallDot(this.label, this.color);
}

class _ScoreSnap {
  final int inning, target, extras, striker, nonStriker, nextIn;
  final int teamRuns, teamWkts, legalBalls, bowlerIdx, maxOvers, drsUsed;
  final bool inningsOver, summaryOpen, freeHit, overDone;
  final String firstSummary;
  final Set<int> drsSeen;
  final List<Batter> batters;
  final List<Bowler> bowlers;
  final List<BallDot> over;
  _ScoreSnap({
    required this.inning, required this.target, required this.inningsOver,
    required this.summaryOpen, required this.freeHit, required this.extras,
    required this.firstSummary, required this.drsSeen, required this.batters,
    required this.bowlers, required this.striker, required this.nonStriker,
    required this.nextIn, required this.teamRuns, required this.teamWkts,
    required this.legalBalls, required this.bowlerIdx, required this.over,
    required this.overDone, required this.maxOvers, required this.drsUsed,
  });
  static Batter cpBat(Batter b) => Batter(b.name)
    ..runs = b.runs
    ..balls = b.balls
    ..fours = b.fours
    ..sixes = b.sixes
    ..out = b.out
    ..fifty = b.fifty
    ..hundred = b.hundred;
  static Bowler cpBowl(Bowler b) => Bowler(b.name)
    ..legalBalls = b.legalBalls
    ..runs = b.runs
    ..wickets = b.wickets
    ..fiveW = b.fiveW;
}

// ============================================================================
//  App root + Login
// ============================================================================

class CricPrismApp extends StatefulWidget {
  const CricPrismApp({super.key});
  @override
  State<CricPrismApp> createState() => _CricPrismAppState();
}

class _CricPrismAppState extends State<CricPrismApp> {
  Athlete? _athlete;
  bool _splashDone = false;
  bool _bootDone = false;

  @override
  void initState() {
    super.initState();
    _boot();
  }

  Future<void> _boot() async {
    try {
      await SupabaseBoot.ensureInitialized().timeout(const Duration(seconds: 6));
      final Session? s = SupabaseBoot.client?.auth.currentSession;
      if (s != null) _athlete = athleteFromUser(s.user);
    } catch (_) {}
    if (mounted) setState(() => _bootDone = true);
  }

  Future<void> _logout() async {
    try {
      await SupabaseBoot.client?.auth.signOut();
    } catch (_) {}
    if (mounted) setState(() => _athlete = null);
  }

  @override
  Widget build(BuildContext context) {
    final Athlete? a = _athlete;
    Widget home;
    if (!_splashDone) {
      home = SplashIntroScreen(onDone: () {
        if (mounted) setState(() => _splashDone = true);
      });
    } else if (!_bootDone) {
      home = const Scaffold(body: Center(child: CircularProgressIndicator()));
    } else if (a == null) {
      home = LoginScreen(onLoggedIn: (Athlete x) => setState(() => _athlete = x));
    } else {
      home = HudScreen(athlete: a, onLogout: _logout);
    }
    return MaterialApp(
      title: 'CricPrism',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        scaffoldBackgroundColor: Colors.black,
        colorScheme:
            ColorScheme.fromSeed(seedColor: Pal.cyan, brightness: Brightness.dark),
      ),
      home: home,
    );
  }
}

class LoginScreen extends StatefulWidget {
  final ValueChanged<Athlete> onLoggedIn;
  const LoginScreen({super.key, required this.onLoggedIn});
  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _email = TextEditingController();
  final TextEditingController _password = TextEditingController();
  final TextEditingController _age = TextEditingController(text: '18');
  String _role = kRoles[2];
  String? _photo;
  bool _signUp = false;
  bool _busy = false;
  bool _hidePw = true;
  String _error = '';
  String _info = '';

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    _password.dispose();
    _age.dispose();
    super.dispose();
  }

  int get _ageValue => clampI(int.tryParse(_age.text.trim()) ?? 18, 5, 90);

  Future<void> _pickPhoto() async {
    final String? p = await pickPhotoPath();
    if (p != null && mounted) setState(() => _photo = p);
  }

  void _guest() {
    final String n = _name.text.trim();
    widget.onLoggedIn(Athlete(
      name: n.isEmpty ? 'Guest' : n,
      email: 'guest@local',
      role: _role,
      age: _ageValue,
      photoPath: _photo,
      isGuest: true,
    ));
  }

  Future<void> _submit() async {
    final String email = _email.text.trim().toLowerCase();
    final String pw = _password.text;
    if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) {
      setState(() {
        _error = 'Enter a valid email address.';
        _info = '';
      });
      return;
    }
    if (pw.length < 6) {
      setState(() {
        _error = 'Password must be at least 6 characters.';
        _info = '';
      });
      return;
    }
    if (!SupabaseBoot.isConfigured) {
      setState(() {
        _error =
            'Set SUPABASE_URL and SUPABASE_ANON_KEY in lib/login_screen.dart, or tap Continue as Guest.';
        _info = '';
      });
      return;
    }
    setState(() {
      _busy = true;
      _error = '';
      _info = '';
    });
    try {
      await SupabaseBoot.ensureInitialized();
      final GoTrueClient auth = Supabase.instance.client.auth;
      final String typed = _name.text.trim();
      if (_signUp) {
        final AuthResponse r = await auth.signUp(
          email: email,
          password: pw,
          data: <String, dynamic>{
            'name': typed.isEmpty ? nameFromEmail(email) : typed,
            'role': _role,
            'age': _ageValue,
            'photo_path': _photo,
            'is_pro': false,
          },
        );
        final User? u = r.user;
        if (r.session != null && u != null) {
          if (mounted) {
            widget.onLoggedIn(athleteFromUser(u,
                name: typed, role: _role, age: _ageValue, photo: _photo));
          }
        } else if (mounted) {
          setState(() => _info = 'Account created. Check your email to confirm, then Sign In.');
        }
      } else {
        final AuthResponse r = await auth.signInWithPassword(email: email, password: pw);
        final User? u = r.user;
        if (u != null) {
          if (mounted) {
            widget.onLoggedIn(athleteFromUser(u,
                name: typed, role: _role, age: _ageValue, photo: _photo));
          }
        } else if (mounted) {
          setState(() => _error = 'Sign in failed. Please try again.');
        }
      }
    } on AuthException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Network error. Check your internet connection.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  InputDecoration _deco(String label, IconData icon, {Widget? suffix}) {
    return InputDecoration(
      labelText: label,
      isDense: true,
      filled: true,
      fillColor: tint(Colors.white, 0.06),
      prefixIcon: Icon(icon, color: Pal.cyan, size: 20),
      suffixIcon: suffix,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
    );
  }

  Widget _brand() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        const Icon(Icons.sports_cricket, size: 64, color: Pal.cyan),
        const SizedBox(height: 8),
        Text('CRICPRISM', style: ts(30, w: FontWeight.w900, ls: 4)),
        const SizedBox(height: 4),
        Text('LIVE BROADCAST · SPEED RADAR · AI DRS',
            textAlign: TextAlign.center,
            style: ts(10, color: Pal.cyan, ls: 1.6, w: FontWeight.w800)),
        const SizedBox(height: 12),
        Text('Athlete login', style: ts(13, color: Pal.dim)),
      ],
    );
  }

  Widget _tab(String label, bool sel) {
    return Expanded(
      child: GestureDetector(
        onTap: _busy
            ? null
            : () => setState(() {
                  _signUp = label == 'SIGN UP';
                  _error = '';
                  _info = '';
                }),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: sel ? Pal.cyan : Colors.transparent,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: tint(Pal.cyan, 0.5)),
          ),
          child: Center(
            child: Text(label,
                style: ts(11, color: sel ? Colors.black : Pal.ink, w: FontWeight.w800, ls: 1)),
          ),
        ),
      ),
    );
  }

  Widget _form() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: panelDeco(radius: 18),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(children: <Widget>[
            _tab('SIGN IN', !_signUp),
            const SizedBox(width: 8),
            _tab('SIGN UP', _signUp),
          ]),
          const SizedBox(height: 10),
          TextField(
            controller: _name,
            textCapitalization: TextCapitalization.words,
            decoration: _deco('Player name', Icons.person),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _email,
            keyboardType: TextInputType.emailAddress,
            decoration: _deco('Email', Icons.mail),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _password,
            obscureText: _hidePw,
            onSubmitted: (String _) => _busy ? null : _submit(),
            decoration: _deco(
              'Password',
              Icons.lock,
              suffix: IconButton(
                icon: Icon(_hidePw ? Icons.visibility : Icons.visibility_off, size: 20),
                onPressed: () => setState(() => _hidePw = !_hidePw),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: <Widget>[
              Expanded(
                flex: 3,
                child: roleDropdown(_role, (String v) => setState(() => _role = v)),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 72,
                child: TextField(
                  controller: _age,
                  keyboardType: TextInputType.number,
                  inputFormatters: <TextInputFormatter>[
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(2),
                  ],
                  decoration: InputDecoration(
                    labelText: 'Age',
                    isDense: true,
                    filled: true,
                    fillColor: tint(Colors.white, 0.06),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              GestureDetector(
                onTap: _pickPhoto,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: <Widget>[
                    profileAvatar(_name.text.isEmpty ? 'P' : _name.text, _photo, 20),
                    const Positioned(
                      right: -2,
                      bottom: -2,
                      child: Icon(Icons.add_a_photo, size: 14, color: Pal.amber),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (_error.isNotEmpty) ...<Widget>[
            const SizedBox(height: 8),
            Text(_error, style: ts(11, color: Pal.red)),
          ],
          if (_info.isNotEmpty) ...<Widget>[
            const SizedBox(height: 8),
            Text(_info, style: ts(11, color: Pal.green)),
          ],
          const SizedBox(height: 12),
          FilledButton(
            onPressed: _busy ? null : _submit,
            child: _busy
                ? const SizedBox(
                    width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : Text(_signUp ? 'CREATE ACCOUNT' : 'SIGN IN',
                    style: ts(13, color: Colors.black, w: FontWeight.w900, ls: 1)),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: _busy ? null : _guest,
            child: const Text('CONTINUE AS GUEST'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      resizeToAvoidBottomInset: true,
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: <Color>[Color(0xFF031109), Color(0xFF06223A)],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 780),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: <Widget>[
                    Expanded(flex: 4, child: _brand()),
                    const SizedBox(width: 20),
                    Expanded(flex: 6, child: _form()),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ============================================================================
//  HUD screen
// ============================================================================

class HudScreen extends StatefulWidget {
  final Athlete athlete;
  final VoidCallback onLogout;
  const HudScreen({super.key, required this.athlete, required this.onLogout});
  @override
  State<HudScreen> createState() => _HudScreenState();
}

class _HudScreenState extends State<HudScreen>
    with WidgetsBindingObserver, TickerProviderStateMixin {
  final Random _rnd = Random();
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  // Camera + radar
  CameraController? _cam;
  bool _camReady = false;
  bool _camBusy = false;
  final MotionRadar _radar = MotionRadar();
  bool _detect = true;
  double _sens = 0.25;
  final ValueNotifier<String> _radarStatus = ValueNotifier<String>('NO CAMERA - SIM');

  late final AnimationController _traceCtl;
  late final AnimationController _pulseCtl;
  late final AnimationController _celebCtl;

  AppMode _mode = AppMode.match;
  ViewAngle _view = ViewAngle.frontOn;
  BallWear _wear = BallWear.brandNew;
  PitchCond _pitch = PitchCond.greenSeamer;

  double _yards = 22.0;
  double get _pitchM => _yards * 0.9144;
  double _targetSpeed = 135;
  double _topSpeed = 0;
  int _scoreSum = 0;
  int _count = 0;

  Delivery? _cur;
  TrajectoryPath? _path;
  Delivery? _inFlight;
  BallOutcome? _inFlightOutcome;
  Delivery? _awaiting;
  bool _replaying = false;
  bool _drsOpen = false;
  final List<Delivery> _history = <Delivery>[];
  int _seq = 0;

  // Scoring
  late Squad _sqA;
  late Squad _sqB;
  int _inning = 1;
  int _target = 0;
  bool _inningsOver = false;
  bool _summaryOpen = false;
  bool _freeHit = false;
  int _extras = 0;
  String _firstSummary = '';
  final Set<int> _drsSeen = <int>{};
  double _screenAspect = 16 / 9;
  int _ballMask = 7;
  List<Batter> _batters = <Batter>[];
  List<Bowler> _bowlers = <Bowler>[];
  int _striker = 0;
  int _nonStriker = 1;
  int _nextIn = 2;
  int _teamRuns = 0;
  int _teamWkts = 0;
  int _legalBalls = 0;
  int _bowlerIdx = 0;
  final List<BallDot> _over = <BallDot>[];
  bool _overDone = false;
  int _maxOvers = 5;

  bool _simAuto = false;
  Timer? _simTimer;

  // Practice auto-bowl, DRS quota, video analysis, multi-cam, milestones
  bool _autoBowl = false;
  Timer? _autoBowlTimer;
  int _drsUsed = 0;
  static const int _drsFree = 3;
  bool _autoDrsAfterFlight = false;
  bool _remoteFlight = false;
  final MultiCamSync _sync = MultiCamSync();
  final BallTracker _tracker = BallTracker();
  double _speedTrim = 1.0;
  StreamSubscription<SyncEvent>? _syncSub;
  final List<Milestone> _milestones = <Milestone>[];
  bool _cardOpen = false;
  final TextEditingController _pcName = TextEditingController();
  final TextEditingController _pcAge = TextEditingController();

  String _celebText = '';
  String _celebSub = '';
  Color _celebColor = Pal.green;

  final TextEditingController _tcBat = TextEditingController();
  final TextEditingController _tcBowl = TextEditingController();
  final TextEditingController _tcOvers = TextEditingController();
  final List<TextEditingController> _tcA =
      List<TextEditingController>.generate(11, (int i) => TextEditingController());
  final List<TextEditingController> _tcB =
      List<TextEditingController>.generate(11, (int i) => TextEditingController());

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initSquads();
    _syncSub = _sync.events.listen(_onSyncEvent);
    _traceCtl = AnimationController(vsync: this, duration: const Duration(milliseconds: 2000))
      ..addStatusListener(_onTraceStatus);
    _pulseCtl = AnimationController(vsync: this, duration: const Duration(milliseconds: 2600))
      ..repeat();
    _celebCtl = AnimationController(vsync: this, duration: const Duration(milliseconds: 2300));
    _radar.pitchM = _pitchM;
    _radar.colorMask = _ballMask;
    _radar.reset();
    _applySens();
    _resetInnings();
    _initCamera();
    _initTracker();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _simTimer?.cancel();
    _autoBowlTimer?.cancel();
    _syncSub?.cancel();
    unawaited(_sync.dispose());
    if (_bridgeAttached) _nodeBridge.dispose();
    _clipQueue.dispose();
    _mixer.dispose();
    _tracker.status.removeListener(_onTrackerStatus);
    unawaited(_tracker.dispose());
    _pcName.dispose();
    _pcAge.dispose();
    _traceCtl.dispose();
    _pulseCtl.dispose();
    _celebCtl.dispose();
    _radarStatus.dispose();
    _tcBat.dispose();
    _tcBowl.dispose();
    _tcOvers.dispose();
    for (final TextEditingController c in _tcA) {
      c.dispose();
    }
    for (final TextEditingController c in _tcB) {
      c.dispose();
    }
    final CameraController? c = _cam;
    _cam = null;
    _disposeCam(c);
    unawaited(Voice.stop());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      final CameraController? c = _cam;
      _cam = null;
      if (mounted) setState(() => _camReady = false);
      _disposeCam(c);
    } else if (state == AppLifecycleState.resumed) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      if (_cam == null) _initCamera();
    }
  }

  Future<void> _disposeCam(CameraController? c) async {
    if (c == null) return;
    try {
      if (c.value.isStreamingImages) await c.stopImageStream();
    } catch (_) {}
    try {
      await c.dispose();
    } catch (_) {}
  }

  // --------------------------------------------------------------------------
  //  Camera + radar
  // --------------------------------------------------------------------------

  Future<void> _initCamera() async {
    if (_camBusy) return;
    _camBusy = true;
    try {
      if (gCameras.isEmpty) {
        _radarStatus.value = 'NO CAMERA - SIM';
        if (mounted) setState(() => _camReady = false);
        return;
      }
      final CameraDescription desc = gCameras.firstWhere(
          (CameraDescription c) => c.lensDirection == CameraLensDirection.back,
          orElse: () => gCameras.first);
      final CameraController ctl = CameraController(
        desc,
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.yuv420,
      );
      await ctl.initialize();
      if (!mounted) {
        await ctl.dispose();
        return;
      }
      _cam = ctl;
      setState(() => _camReady = true);
      _radarStatus.value = 'RADAR ARMED';
      if (_detect) await _startStream();
    } catch (_) {
      _cam = null;
      if (mounted) {
        _radarStatus.value = 'CAMERA DENIED - SIM';
        setState(() => _camReady = false);
      }
    } finally {
      _camBusy = false;
    }
  }

  Future<void> _startStream() async {
    final CameraController? c = _cam;
    if (c == null || !c.value.isInitialized || c.value.isStreamingImages) return;
    try {
      _radar.reset();
      await c.startImageStream(_onFrame);
      if (mounted) _radarStatus.value = 'RADAR ARMED';
    } catch (_) {
      if (mounted) _radarStatus.value = 'RADAR UNAVAILABLE';
    }
  }

  Future<void> _stopStream() async {
    final CameraController? c = _cam;
    if (c == null) return;
    try {
      if (c.value.isStreamingImages) await c.stopImageStream();
    } catch (_) {}
  }

  void _setDetect(bool v) {
    setState(() => _detect = v);
    if (v) {
      _startStream();
    } else {
      _stopStream();
    }
  }

  void _applySens() {
    _radar.threshold = (60 - _sens * 46).round();
  }

  // --------------------------------------------------------------------------
  //  On-device AI ball tracker (falls back to MotionRadar when no model is present)
  // --------------------------------------------------------------------------

  Future<void> _initTracker() async {
    _tracker.onDelivery = _onAiDelivery;
    _tracker.status.addListener(_onTrackerStatus);
    await _tracker.init();
    if (mounted) setState(() {});
  }

  void _onTrackerStatus() {
    if (!mounted || !_detect || !_tracker.isModelLoaded) return;
    _radarStatus.value = _tracker.status.value.text;
  }

  void _onAiDelivery(TrackedDelivery td) {
    if (!mounted || !_detect || _drsOpen || _inFlight != null) return;
    _launch(speed: td.speedKmh, tracked: td);
  }

  void _onFrame(CameraImage img) {
    if (!_detect || !mounted) return;
    if (_drsOpen || _inFlight != null) {
      _radar.reset();
      _tracker.reset();
      return;
    }
    if (_tracker.isModelLoaded) {
      _tracker.configure(PitchCalibration(
        pitchM: _pitchM,
        screenAspect: _screenAspect,
        boxL: MotionRadar.boxL,
        boxR: MotionRadar.boxR,
        boxT: MotionRadar.boxT,
        boxB: MotionRadar.boxB,
      ));
      _tracker.speedScale = _speedTrim;
      _tracker.submit(img);
      return;
    }
    _radar.screenAspect = _screenAspect;
    double? kmh;
    try {
      kmh = _radar.process(img);
    } catch (_) {
      kmh = null;
    }
    if (kmh != null) kmh = (kmh * _speedTrim * 10).round() / 10;
    final String st = kmh != null
        ? 'LOCKED ${kmh.toStringAsFixed(1)} KM/H · ${(_radar.confidence * 100).round()}% ${_radar.colorName}'
        : _radar.statusText;
    if (_radarStatus.value != st) _radarStatus.value = st;
    if (kmh != null) _launch(speed: kmh, outcome: null);
  }

  void _toast(String msg) {
    if (!mounted) return;
    final ScaffoldMessengerState m = ScaffoldMessenger.of(context);
    m.hideCurrentSnackBar();
    m.showSnackBar(SnackBar(
      content: Text(msg, style: ts(13)),
      duration: const Duration(milliseconds: 1800),
      behavior: SnackBarBehavior.floating,
      width: 360,
    ));
  }

  // --------------------------------------------------------------------------
  //  Scoring engine
  // --------------------------------------------------------------------------


  BallDot _dotFor(int runs) {
    switch (runs) {
      case 0:
        return const BallDot('0', Color(0xFF4A5A6E));
      case 1:
        return const BallDot('1', Color(0xFF2E86DE));
      case 2:
        return const BallDot('2', Color(0xFF00B8D4));
      case 3:
        return const BallDot('3', Color(0xFF00B8D4));
      case 4:
        return const BallDot('4', Pal.green);
      case 6:
        return const BallDot('6', Pal.purple);
      default:
        return BallDot('$runs', Pal.cyan);
    }
  }

  void _celebrate(String text, String sub, Color color) {
    _celebText = text;
    _celebSub = sub;
    _celebColor = color;
    _celebCtl.forward(from: 0);
    HapticFeedback.mediumImpact();
  }

  String _applyScore(BallOutcome o0, Delivery? d) {
    if (_inningsOver) {
      if (d != null) d.outcome = '-';
      return 'Innings is over.';
    }
    BallOutcome o = o0;
    String freeHitNote = '';
    if (o.wicket && _freeHit) {
      o = const BallOutcome(runs: 0);
      freeHitNote = ' Free hit, not out.';
    }
    if (_overDone) {
      _over.clear();
      _overDone = false;
      _bowlerIdx = _nextBowler();
    }
    final Bowler bowler = _bowlers[_bowlerIdx];
    final StringBuffer sb = StringBuffer();

    if (o.wide) {
      final int extra = o.runs;
      final int total = 1 + extra;
      _teamRuns += total;
      _extras += total;
      bowler.runs += total;
      if (extra.isOdd) {
        final int tmp = _striker;
        _striker = _nonStriker;
        _nonStriker = tmp;
      }
      final String dotLbl = extra > 0 ? 'Wd+$extra' : 'Wd';
      _over.add(BallDot(dotLbl, Pal.amber));
      if (d != null) {
        d.outcome = extra > 0 ? 'WD+$extra' : 'WD';
        d.runs = total;
      }
      final String? e = _checkInningsEnd();
      final String msg = extra > 0
          ? 'Wide plus $extra! $total runs added.'
          : 'Wide ball. Extra delivery.';
      return "$msg${e == null ? '' : ' $e'}";
    }
    if (o.noBall) {
      final int batRuns = o.runs;
      final int total = 1 + batRuns;
      _teamRuns += total;
      _extras += 1;
      bowler.runs += total;
      final Batter striker = _batters[_striker];
      striker.balls += 1;
      if (batRuns > 0) {
        striker.runs += batRuns;
        if (batRuns == 4) striker.fours += 1;
        if (batRuns == 6) striker.sixes += 1;
        if (striker.runs >= 100 && !striker.hundred) {
          striker.hundred = true;
          striker.fifty = true;
        } else if (striker.runs >= 50 && !striker.fifty) {
          striker.fifty = true;
        }
        if (batRuns.isOdd) {
          final int tmp = _striker;
          _striker = _nonStriker;
          _nonStriker = tmp;
        }
      }
      _freeHit = true;
      final String dotLbl = batRuns > 0 ? 'Nb+$batRuns' : 'Nb';
      _over.add(BallDot(dotLbl, Pal.red));
      if (d != null) {
        d.outcome = batRuns > 0 ? 'NB+$batRuns' : 'NB';
        d.runs = total;
      }
      final String? e = _checkInningsEnd();
      final String msg = batRuns > 0
          ? 'No ball plus $batRuns! $total runs. Free hit next.'
          : 'No ball. Free hit next.';
      return "$msg${e == null ? '' : ' $e'}";
    }

    final Batter striker = _batters[_striker];
    striker.balls += 1;
    bowler.legalBalls += 1;
    _legalBalls += 1;

    if (o.wicket) {
      striker.out = true;
      _teamWkts += 1;
      bowler.wickets += 1;
      if (bowler.wickets >= 5 && !bowler.fiveW) {
        bowler.fiveW = true;
        _queueMilestone('5W', bow: bowler);
      }
      _over.add(const BallDot('W', Pal.red));
      if (d != null) d.outcome = 'W';
      final String kind = (d == null || d.wicketKind.isEmpty) ? 'CAUGHT' : d.wicketKind;
      switch (kind) {
        case 'BOWLED':
          sb.write('Bowled him! Timber. Wicket!');
          break;
        case 'LBW':
          sb.write('Leg before wicket! Wicket!');
          break;
        default:
          sb.write('Caught! Wicket!');
      }
      _celebrate('WICKET!', kind, Pal.red);
      if (_teamWkts < 10 && _nextIn < _batters.length) {
        _striker = _nextIn;
        _nextIn += 1;
      }
    } else {
      striker.runs += o.runs;
      if (striker.runs >= 100 && !striker.hundred) {
        striker.hundred = true;
        striker.fifty = true;
        _queueMilestone('100*', bat: striker);
      } else if (striker.runs >= 50 && !striker.fifty) {
        striker.fifty = true;
        _queueMilestone('50*', bat: striker);
      }
      bowler.runs += o.runs;
      _teamRuns += o.runs;
      _over.add(_dotFor(o.runs));
      if (d != null) d.outcome = '${o.runs}';
      if (d != null) d.runs = o.runs;
      if (d != null && o.runs > 0) d.shotAngle = _rnd.nextDouble() * 2 * pi;
      switch (o.runs) {
        case 0:
          sb.write('Dot ball.');
          break;
        case 1:
          sb.write('Single taken.');
          break;
        case 2:
          sb.write('Two runs.');
          break;
        case 3:
          sb.write('Three runs.');
          break;
        case 4:
          striker.fours += 1;
          sb.write('Four! Cracked to the boundary.');
          _celebrate('FOUR!', 'BOUNDARY', Pal.green);
          break;
        case 6:
          striker.sixes += 1;
          final int dist = 68 + _rnd.nextInt(46);
          sb.write('Six! Massive hit, $dist metres.');
          _celebrate('SIX!', '$dist m', Pal.purple);
          break;
        default:
          sb.write('${o.runs} runs.');
      }
    }

    if (!o.wicket && o.runs.isOdd) {
      final int tmp = _striker;
      _striker = _nonStriker;
      _nonStriker = tmp;
    }
    if (_legalBalls % 6 == 0) {
      final int tmp = _striker;
      _striker = _nonStriker;
      _nonStriker = tmp;
      _overDone = true;
      if (_legalBalls < _maxOvers * 6) {
        sb.write(' Over complete. $_teamRuns for $_teamWkts after ${_legalBalls ~/ 6} overs.');
      }
    }
    _freeHit = false;
    sb.write(freeHitNote);
    final String? endReason = _checkInningsEnd();
    if (endReason != null) sb.write(' $endReason');
    return sb.toString();
  }

  // --------------------------------------------------------------------------
  //  Delivery flow
  // --------------------------------------------------------------------------

  BallOutcome _randomOutcome() {
    final double r = _rnd.nextDouble();
    if (r < 0.32) return const BallOutcome(runs: 0);
    if (r < 0.58) return const BallOutcome(runs: 1);
    if (r < 0.68) return const BallOutcome(runs: 2);
    if (r < 0.70) return const BallOutcome(runs: 3);
    if (r < 0.82) return const BallOutcome(runs: 4);
    if (r < 0.88) return const BallOutcome(runs: 6);
    if (r < 0.94) return BallOutcome.wicketBall;
    return BallOutcome.wideBall;
  }

  void _onTraceStatus(AnimationStatus s) {
    if (s != AnimationStatus.completed) return;
    if (_replaying) {
      if (mounted) setState(() => _replaying = false);
      return;
    }
    _finalizeFlight();
  }

  void _finishFlight() {
    if (_inFlight == null) return;
    _traceCtl.value = 1.0;
    if (_inFlight != null) _finalizeFlight();
  }

  void _launch(
      {double? speed, BallOutcome? outcome, bool fromRemote = false, TrackedDelivery? tracked}) {
    if (_drsOpen) return;
    if (_mode == AppMode.match && _inningsOver) {
      if (speed == null && !fromRemote) _toast('Innings complete - tap INNINGS OVER for the summary.');
      return;
    }
    _finishFlight();
    final Delivery? a = _awaiting;
    if (a != null) {
      _awaiting = null;
      _applyScore(const BallOutcome(runs: 0), a);
    }
    _seq += 1;
    final bool match = _mode == AppMode.match;
    final Delivery d = tracked != null
        ? PhysicsEngine.fromTracked(
            id: _seq,
            wear: _wear,
            pitch: _pitch,
            target: _targetSpeed,
            pitchM: _pitchM,
            td: tracked,
          )
        : PhysicsEngine.generate(
            rnd: _rnd,
            id: _seq,
            wear: _wear,
            pitch: _pitch,
            target: _targetSpeed,
            pitchM: _pitchM,
            speedOverride: speed,
            outcome: match ? outcome : null,
          );
    _inFlight = d;
    _remoteFlight = fromRemote;
    _inFlightOutcome = match ? outcome : null;
    if (!fromRemote && _sync.isActive) {
      _sync.trigger(SyncEventType.release, data: <String, dynamic>{'speed': d.speed});
    }
    setState(() {
      _cur = d;
      _path = TrajectoryPath.build(d);
      _replaying = false;
    });
    _traceCtl.duration =
        Duration(milliseconds: clampI((4300 - d.speed * 17).round(), 1500, 3800));
    _traceCtl.forward(from: 0);
  }

  void _finalizeFlight() {
    final Delivery? d = _inFlight;
    if (d == null) return;
    final BallOutcome? o = _inFlightOutcome;
    _inFlight = null;
    _inFlightOutcome = null;
    _history.insert(0, d);
    if (_history.length > 60) _history.removeLast();
    _count += 1;
    _scoreSum += d.coach;
    if (d.speed > _topSpeed) _topSpeed = d.speed;

    final StringBuffer sp = StringBuffer(
        '${d.speed.round()} kilometres per hour. ${d.length.speech}. ${d.line.speech}. Swing ${d.swingDeg.abs().toStringAsFixed(1)} degrees.');
    if (_mode == AppMode.practice) {
      d.outcome = d.hitsStumps ? 'STUMPS' : 'NETS';
      sp.write(' Coach score ${d.coach}.');
    } else if (_remoteFlight) {
      d.outcome = 'CAM';
    } else if (o != null) {
      sp.write(' ${_applyScore(o, d)}');
    } else {
      _awaiting = null;
      d.outcome = "CAM";
      // skip scorecard update
    }
    if (mounted) setState(() {});
    Voice.say(sp.toString());
    if (!_remoteFlight && _sync.isActive) _sync.trigger(SyncEventType.impact);
    if (_autoDrsAfterFlight) {
      _autoDrsAfterFlight = false;
      Future<void>.delayed(const Duration(milliseconds: 600), () {
        if (mounted) _openDrs();
      });
    }
  }

  final stt.SpeechToText _stt = stt.SpeechToText();
  bool _voiceListening = false;

  void _openExtraPicker({required bool isWide}) {
    final String tag = isWide ? 'WD' : 'NB';
    final Color col = isWide ? Pal.amber : Pal.red;
    showDialog<void>(
      context: context,
      builder: (BuildContext ctx) => Dialog(
        backgroundColor: const Color(0xFF0D1522),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: col, width: 1.2),
        ),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                isWide ? 'WIDE + EXTRA RUNS' : 'NO BALL + BAT RUNS',
                style: TextStyle(
                  color: col,
                  fontSize: 13,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.8,
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: <int>[0, 1, 2, 3, 4, 6].map((int r) {
                  final String lbl = r == 0 ? '$tag (1)' : '$tag+$r (${1 + r})';
                  return ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF16243A),
                      foregroundColor: Colors.white,
                      side: BorderSide(color: col, width: 1),
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    ),
                    onPressed: () {
                      Navigator.of(ctx).pop();
                      _score(BallOutcome(runs: r, wide: isWide, noBall: !isWide));
                    },
                    child: Text(lbl, style: const TextStyle(fontWeight: FontWeight.w800)),
                  );
                }).toList(),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _toggleVoiceScoring() async {
    if (_voiceListening) {
      await _stt.stop();
      if (mounted) setState(() => _voiceListening = false);
      return;
    }
    try {
      final bool ok = await _stt.initialize(
        onStatus: (String st) {
          if ((st == 'done' || st == 'notListening') && mounted && _voiceListening) {
            setState(() => _voiceListening = false);
          }
        },
        onError: (_) {
          if (mounted) setState(() => _voiceListening = false);
        },
      );
      if (!ok) {
        _toast('Mic permission ya Speech service ready nahi hai.');
        return;
      }
      if (mounted) setState(() => _voiceListening = true);
      _toast('Bolo: "Six", "Three", "Dot", "Wide plus 4", "No ball 6", "Out"...');
      bool handled = false;
      await _stt.listen(
        listenFor: const Duration(seconds: 6),
        pauseFor: const Duration(seconds: 2),
        onResult: (res) {
          final String words = res.recognizedWords.trim();
          if (words.isEmpty || handled || !res.finalResult) return;
          handled = true;
          if (mounted) setState(() => _voiceListening = false);
          final VoiceScoreCommand cmd = AiVoiceScorer.parse(words);
          if (!cmd.isValid) {
            _toast('Samajh nahi aaya: "$words"');
            return;
          }
          _toast('AI Voice: "$words" -> ${cmd.label}');
          switch (cmd.type) {
            case VoiceCommandType.runs:
              _score(BallOutcome(runs: cmd.runs));
              break;
            case VoiceCommandType.wicket:
              _score(BallOutcome.wicketBall);
              break;
            case VoiceCommandType.wide:
              _score(BallOutcome(runs: cmd.runs, wide: true));
              break;
            case VoiceCommandType.noBall:
              _score(BallOutcome(runs: cmd.runs, noBall: true));
              break;
            case VoiceCommandType.undo:
              _undoLastBall();
              break;
            case VoiceCommandType.unknown:
              break;
          }
        },
      );
    } catch (e) {
      if (mounted) setState(() => _voiceListening = false);
      _toast('Voice error: $e');
    }
  }

  void _score(BallOutcome o) {
    _pushUndo();
    if (_drsOpen) return;
    if (_mode == AppMode.match && _inningsOver) {
      _toast('Innings complete.');
      _showInningsSummary();
      return;
    }
    _finishFlight();
    final Delivery? a = _awaiting;
    if (a != null) {
      _awaiting = null;
      final String s = _applyScore(o, a);
      if (mounted) setState(() {});
      Voice.say(s);
    } else {
      final String s = _applyScore(o, null);
      if (mounted) setState(() {});
      Voice.say(s);
    }
  }

  void _replay() {
    final Delivery? d = _cur;
    if (d == null || _inFlight != null || _drsOpen) {
      _toast('Bowl a delivery first, then use replay.');
      return;
    }
    setState(() => _replaying = true);
    _traceCtl.duration = const Duration(milliseconds: 6500);
    _traceCtl.forward(from: 0);
    Voice.say('Replay.');
  }

  void _toggleSim(bool v) {
    setState(() => _simAuto = v);
    _simTimer?.cancel();
    if (v) {
      _simTimer = Timer.periodic(const Duration(milliseconds: 7000), (Timer t) {
        if (!mounted || _drsOpen || _inFlight != null) return;
        if (_mode == AppMode.match) {
          _score(_randomOutcome());
        } else {
          // _launch(); disabled fake ball
        }
      });
      Voice.say('Auto bowler enabled.');
    } else {
      Voice.say('Auto bowler off.');
    }
  }

  void _setMode(AppMode m) {
    if (m == _mode) return;
    _finishFlight();
    _autoBowlTimer?.cancel();
    _autoBowlTimer = null;
    _autoBowl = false;
    setState(() => _mode = m);
    Voice.say(m == AppMode.match ? 'Match mode.' : 'Practice mode.');
  }

  Future<void> _openDrs() async {
    if (_drsOpen) return;
    _finishFlight();
    final Delivery? d = _cur;
    if (d == null) {
      _toast('Bowl a delivery first, then request a DRS review.');
      return;
    }
    final bool counted = _mode == AppMode.match;
    final bool already = _drsSeen.contains(d.id);
    if (counted && !already && !_pro && _drsUsed >= _drsFree) {
      _toast('Free tier: $_drsFree DRS reviews per match used. Switch to PRO for unlimited.');
      return;
    }
    if (counted && !already) {
      _drsSeen.add(d.id);
      _drsUsed += 1;
    }
    _drsOpen = true;
    final DrsResult res = DrsEngine.evaluate(d);
    final String info = _drsInfo(d);
    await showDialog<void>(
      context: context,
      barrierColor: Colors.black87,
      builder: (BuildContext ctx) => DrsDialog(delivery: d, result: res, pro: _pro, info: info),
    );
    _drsOpen = false;
    if (mounted) setState(() {});
  }

  void _openAnalytics() {
    showDialog<void>(
      context: context,
      barrierColor: Colors.black87,
      builder: (BuildContext ctx) =>
          AnalyticsDialog(history: List<Delivery>.of(_history), pitchM: _pitchM),
    );
  }

  // --------------------------------------------------------------------------
  //  Settings / calibration dialog and team editor
  // --------------------------------------------------------------------------

  Future<void> _openSettings() async {
    await showDialog<void>(
      context: context,
      builder: (BuildContext ctx) {
        return StatefulBuilder(
          builder: (BuildContext ctx2, StateSetter ss) {
            void both(VoidCallback f) {
              setState(f);
              ss(() {});
            }

            Widget chip(String label, double y) {
              final bool sel = (_yards - y).abs() < 0.01;
              return Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  label: Text(label, style: ts(11, color: sel ? Colors.black : Pal.ink)),
                  selected: sel,
                  selectedColor: Pal.cyan,
                  onSelected: (bool v) => both(() {
                    _yards = y;
                    _radar.pitchM = _pitchM;
                  }),
                ),
              );
            }

            return Dialog(
              backgroundColor: const Color(0xF2060D18),
              insetPadding: const EdgeInsets.all(10),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560, maxHeight: 340),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          const Icon(Icons.tune, color: Pal.cyan, size: 18),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text('CALIBRATION & RADAR',
                                style: ts(13, color: Pal.cyan, w: FontWeight.w900, ls: 1.4)),
                          ),
                          InkWell(
                            onTap: () => Navigator.of(ctx2).pop(),
                            child: const Icon(Icons.close, color: Pal.dim),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                          'PITCH DISTANCE  ${_yards.toStringAsFixed(1)} yd = ${_pitchM.toStringAsFixed(2)} m',
                          style: ts(11.5, w: FontWeight.w800)),
                      Slider(
                        value: _yards,
                        min: 16,
                        max: 22,
                        divisions: 12,
                        label: '${_yards.toStringAsFixed(1)} yd',
                        onChanged: (double v) => both(() {
                          _yards = v;
                          _radar.pitchM = _pitchM;
                        }),
                      ),
                      Row(children: <Widget>[
                        chip('GULLY 16', 16),
                        chip('BACKYARD 18', 18),
                        chip('NETS 20', 20),
                        chip('FULL 22', 22),
                      ]),
                      const SizedBox(height: 6),
                      Text(
                          'Set the box on screen from the far end of the pitch to the stumps. Speed = pitch distance / time the ball takes to cross the box.',
                          style: ts(9.5, color: Pal.dim)),
                      const SizedBox(height: 8),
                      Text('MOTION SENSITIVITY  ${(_sens * 100).round()}%',
                          style: ts(11.5, w: FontWeight.w800)),
                      Slider(
                        value: _sens,
                        min: 0,
                        max: 1,
                        onChanged: (double v) => both(() {
                          _sens = v;
                          _applySens();
                        }),
                      ),
                      Text('AI TRACKER · ${_tracker.statusText}',
                          style: ts(10, color: _tracker.isModelLoaded ? Pal.green : Pal.dim, w: FontWeight.w800)),
                      Text('SPEED TRIM  ×${_speedTrim.toStringAsFixed(2)}  (match to a speed gun)',
                          style: ts(11.5, w: FontWeight.w800)),
                      Slider(
                        value: _speedTrim,
                        min: 0.7,
                        max: 1.4,
                        divisions: 28,
                        onChanged: (double v) => both(() {
                          _speedTrim = v;
                          _tracker.speedScale = v;
                        }),
                      ),
                      Text('BALL COLOUR FILTER (fewer false triggers)',
                          style: ts(11.5, w: FontWeight.w800)),
                      Wrap(
                        spacing: 6,
                        children: <Widget>[
                          for (final MapEntry<String, int> e in <String, int>{
                            'ANY': 7,
                            'RED': 1,
                            'NEON': 2,
                            'WHITE': 4,
                          }.entries)
                            ChoiceChip(
                              label: Text(e.key,
                                  style: ts(11, color: _ballMask == e.value ? Colors.black : Pal.ink)),
                              selected: _ballMask == e.value,
                              selectedColor: Pal.cyan,
                              onSelected: (bool v) => both(() {
                                _ballMask = e.value;
                                _radar.colorMask = e.value;
                              }),
                            ),
                        ],
                      ),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text('Optical speed radar (camera)', style: ts(12)),
                        value: _detect,
                        onChanged: (bool v) {
                          _setDetect(v);
                          ss(() {});
                        },
                      ),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text('Demo auto-bowler (simulated, every 7 s)', style: ts(12)),
                        value: _simAuto,
                        onChanged: (bool v) {
                          _toggleSim(v);
                          ss(() {});
                        },
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  List<String> _split(String s) => s
      .split(',')
      .map((String e) => e.trim())
      .where((String e) => e.isNotEmpty)
      .toList();

  // --------------------------------------------------------------------------
  //  Match engine: innings flow, summary, setup
  // --------------------------------------------------------------------------

  Squad get _batSq => _inning == 1 ? _sqA : _sqB;
  Squad get _bowlSq => _inning == 1 ? _sqB : _sqA;
  String get _teamBat => _batSq.name;
  String get _teamBowl => _bowlSq.name;
  bool get _matchStarted => _legalBalls > 0 || _teamRuns > 0 || _teamWkts > 0 || _inning == 2;

  void _initSquads() {
    _sqA = Squad(
      'PRISM XI',
      <String>[
        widget.athlete.name, 'V. Rana', 'S. Iyer', 'K. Dev', 'R. Nair', 'M. Singh',
        'D. Patel', 'H. Verma', 'T. Joshi', 'N. Rao', 'P. Das',
      ],
      cap: 0,
      wk: 4,
      bowlers: <int>[0, 7, 8, 9, 10],
    );
    _sqB = Squad(
      'TITANS',
      <String>[
        'J. Malik', 'S. Khan', 'O. Brooks', 'L. Dunn', 'R. Shaw', 'C. Lee',
        'T. Moyo', 'B. Ali', 'K. Verma', 'D. Roy', 'M. Pillai',
      ],
      cap: 0,
      wk: 3,
      bowlers: <int>[0, 1, 2, 3, 4],
    );
  }

  void _resetInnings() {
    final Squad bat = _batSq;
    final Squad bowl = _bowlSq;
    _batters = List<Batter>.generate(bat.players.length, (int i) => Batter(bat.label(i)));
    _bowlers = bowl.bowlerIdx.map((int i) => Bowler(bowl.label(i))).toList();
    _striker = 0;
    _nonStriker = 1;
    _nextIn = 2;
    _teamRuns = 0;
    _teamWkts = 0;
    _legalBalls = 0;
    _bowlerIdx = 0;
    _extras = 0;
    _freeHit = false;
    _inningsOver = false;
    _summaryOpen = false;
    _over.clear();
    _undoStack.clear();
    _overDone = false;
  }

void _newMatch() {
    _finishFlight();
    _awaiting = null;
    _inning = 1;
    _target = 0;
    _firstSummary = '';
    _drsUsed = 0;
    _drsSeen.clear();
    _milestones.clear();
    _resetInnings();
    if (mounted) setState(() {});
    Voice.say('New match.');
  }

  void _startSecondInnings() {
    _finishFlight();
    _awaiting = null;
    _target = _teamRuns + 1;
    _inning = 2;
    _resetInnings();
    if (mounted) setState(() {});
    Voice.say('Second innings. ${stripTag(_teamBat)} need $_target to win.');
  }

  /// Renames a player everywhere (squads, live scoreboard objects, editor fields).
  void _renamePlayer(String from, String to) {
    final String f = from.trim().toLowerCase();
    for (final Squad s in <Squad>[_sqA, _sqB]) {
      for (int i = 0; i < s.players.length; i++) {
        if (s.players[i].trim().toLowerCase() == f) s.players[i] = to;
      }
    }
    _refreshNames();
  }

  /// Re-applies squad names / tags to the live Batter and Bowler objects (stats untouched).
  void _refreshNames() {
    final Squad bat = _batSq;
    final Squad bowl = _bowlSq;
    for (int i = 0; i < _batters.length && i < bat.players.length; i++) {
      _batters[i].name = bat.label(i);
    }
    final List<int> bi = bowl.bowlerIdx;
    for (int i = 0; i < _bowlers.length && i < bi.length; i++) {
      _bowlers[i].name = bowl.label(bi[i]);
    }
  }

  /// Next bowler in rotation: never the same bowler twice in a row, respects the
  /// per-bowler over quota (1/5 of the innings), safe fallback when everyone is at quota.
  int _nextBowler() {
    final int n = _bowlers.length;
    if (n <= 1) return 0;
    final int quota = max(1, (_maxOvers / 5).ceil());
    for (int k = 1; k <= n; k++) {
      final int j = (_bowlerIdx + k) % n;
      if (j == _bowlerIdx) continue;
      if (_bowlers[j].legalBalls < quota * 6) return j;
    }
    return (_bowlerIdx + 1) % n;
  }

  /// Ends the innings when overs / wickets / target say so. Returns a spoken reason or null.
  String? _checkInningsEnd() {
    if (_inningsOver) return null;
    String? why;
    if (_inning == 2 && _target > 0 && _teamRuns >= _target) {
      why = '${stripTag(_teamBat)} chased down the target!';
    } else if (_teamWkts >= 10) {
      why = 'All out for $_teamRuns.';
    } else if (_legalBalls >= _maxOvers * 6) {
      why = 'Innings complete after $_maxOvers overs! Total $_teamRuns for $_teamWkts.';
    }
    if (why == null) return null;
    _inningsOver = true;
    _celebrate('INNINGS OVER', '$_teamRuns/$_teamWkts', Pal.amber);
    Future<void>.delayed(const Duration(milliseconds: 2600), () {
      if (mounted) _showInningsSummary();
    });
    return why;
  }

  String _resultText() {
    if (_inning != 2) return '';
    final int first = _target - 1;
    if (_teamRuns >= _target) return '$_teamBat won by ${10 - _teamWkts} wickets';
    if (_teamRuns == first) return 'Match tied';
    return '$_teamBowl won by ${first - _teamRuns} runs';
  }

  Widget _sumRow(String a, String b, String c, {bool head = false, Color? col}) {
    final TextStyle st = ts(head ? 9 : 11,
        color: col ?? (head ? Pal.dim : Pal.ink), w: head ? FontWeight.w800 : FontWeight.w700, ls: head ? 1 : 0.2);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(children: <Widget>[
        Expanded(flex: 5, child: Text(a, maxLines: 1, overflow: TextOverflow.ellipsis, style: st)),
        Expanded(flex: 3, child: Text(b, textAlign: TextAlign.right, style: st)),
        Expanded(flex: 4, child: Text(c, textAlign: TextAlign.right, style: st)),
      ]),
    );
  }

  Future<void> _showInningsSummary() async {
    if (_summaryOpen || !mounted || !_inningsOver) return;
    _summaryOpen = true;
    final bool first = _inning == 1;
    final String overs = '${_legalBalls ~/ 6}.${_legalBalls % 6}';
    final double rr = _legalBalls == 0 ? 0.0 : _teamRuns * 6.0 / _legalBalls;
    final String result = _resultText();
    final String line = '$_teamBat $_teamRuns/$_teamWkts ($overs ov)';
    if (first) _firstSummary = line;
    Voice.say(first
        ? 'Innings complete. ${stripTag(_teamBat)} ${_teamRuns} for $_teamWkts. Target $_teamRuns plus one.'
        : 'Match complete. $result.');

    final List<Widget> bats = <Widget>[_sumRow('BATTER', 'R (B)', '4s/6s · SR', head: true)];
    for (int i = 0; i < _batters.length; i++) {
      final Batter b = _batters[i];
      if (b.balls == 0 && !b.out && i != _striker && i != _nonStriker) continue;
      bats.add(_sumRow('${b.name}${b.out ? ' †' : '*'}', '${b.runs} (${b.balls})',
          '${b.fours}/${b.sixes} · ${b.sr.toStringAsFixed(0)}'));
    }
    final List<Widget> bowls = <Widget>[_sumRow('BOWLER', 'O-R-W', 'ECO', head: true)];
    for (final Bowler b in _bowlers) {
      if (b.legalBalls == 0) continue;
      bowls.add(_sumRow(b.name, '${b.overs}-${b.runs}-${b.wickets}', b.eco.toStringAsFixed(2)));
    }

    final String? action = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black87,
      builder: (BuildContext ctx) {
        return Dialog(
          backgroundColor: const Color(0xF2060D18),
          insetPadding: const EdgeInsets.all(8),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640, maxHeight: 350),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Row(children: <Widget>[
                    const Icon(Icons.flag, color: Pal.amber, size: 18),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(first ? 'INNINGS 1 COMPLETE' : 'MATCH COMPLETE',
                          style: ts(13, color: Pal.amber, w: FontWeight.w900, ls: 1.4)),
                    ),
                    Text('INN $_inning · $_maxOvers OV', style: ts(10, color: Pal.dim, ls: 1)),
                  ]),
                  const SizedBox(height: 6),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text('$_teamBat  $_teamRuns/$_teamWkts',
                        style: ts(30, w: FontWeight.w900, ls: 1)),
                  ),
                  Text('$overs overs · RR ${rr.toStringAsFixed(2)} · extras $_extras',
                      style: ts(11, color: Pal.cyan, w: FontWeight.w700)),
                  if (!first)
                    Text('1st innings: $_firstSummary · target $_target',
                        style: ts(10.5, color: Pal.dim)),
                  if (result.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 6),
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: tint(Pal.green, 0.2),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Pal.green),
                      ),
                      child: Center(
                          child: Text(result.toUpperCase(),
                              style: ts(15, color: Pal.green, w: FontWeight.w900, ls: 1))),
                    ),
                  ],
                  const SizedBox(height: 8),
                  ...bats,
                  const SizedBox(height: 6),
                  ...bowls,
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: <Widget>[
                      TextButton(
                        onPressed: () => Navigator.of(ctx).pop('new'),
                        child: const Text('NEW MATCH'),
                      ),
                      const SizedBox(width: 8),
                      if (first)
                        FilledButton(
                          onPressed: () => Navigator.of(ctx).pop('next'),
                          child: Text('START 2ND INNINGS · TARGET ${_teamRuns + 1}',
                              style: ts(11, color: Colors.black, w: FontWeight.w900)),
                        )
                      else
                        FilledButton(
                          onPressed: () => Navigator.of(ctx).pop('close'),
                          child: Text('CLOSE',
                              style: ts(12, color: Colors.black, w: FontWeight.w900)),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
    _summaryOpen = false;
    if (!mounted) return;
    if (action == 'next') {
      _startSecondInnings();
    } else if (action == 'new') {
      _newMatch();
    }
  }

  String _cleanPlayer(String raw, String fallback) {
    final String t = stripTag(raw).trim();
    if (t.isEmpty) return fallback;
    return t.length > 20 ? t.substring(0, 20) : t;
  }

  /// Validates and applies the match-setup dialog. Returns an error message or ''.
  String _applySetup(_SquadDraft dA, _SquadDraft dB) {
    final int? ov = int.tryParse(_tcOvers.text.trim());
    if (ov == null || ov < 1 || ov > 50) return 'Overs must be between 1 and 50.';
    if (_matchStarted && ov * 6 <= _legalBalls) {
      return 'Overs limit must be above the ${_legalBalls ~/ 6}.${_legalBalls % 6} already bowled.';
    }
    String nm(String raw, String fallback) {
      final String t = raw.trim().toUpperCase();
      if (t.isEmpty) return fallback;
      return t.length > 18 ? t.substring(0, 18) : t;
    }

    final bool started = _matchStarted;
    setState(() {
      _maxOvers = ov;
      _sqA.name = nm(_tcBat.text, _sqA.name);
      _sqB.name = nm(_tcBowl.text, _sqB.name);
      for (int i = 0; i < 11; i++) {
        _sqA.players[i] = _cleanPlayer(_tcA[i].text, 'Player ${i + 1}');
        _sqB.players[i] = _cleanPlayer(_tcB[i].text, 'Player ${i + 1}');
        if (!started) {
          _sqA.bowler[i] = dA.bowler[i];
          _sqB.bowler[i] = dB.bowler[i];
        }
      }
      _sqA.cap = dA.cap;
      _sqA.wk = dA.wk;
      _sqB.cap = dB.cap;
      _sqB.wk = dB.wk;
      if (started) {
        _refreshNames();
      } else {
        _resetInnings();
      }
    });
    return '';
  }

  Future<void> _openEditor() async {
    _tcBat.text = _sqA.name;
    _tcBowl.text = _sqB.name;
    _tcOvers.text = '$_maxOvers';
    for (int i = 0; i < 11; i++) {
      _tcA[i].text = _sqA.players[i];
      _tcB[i].text = _sqB.players[i];
    }
    final _SquadDraft dA = _SquadDraft(_sqA);
    final _SquadDraft dB = _SquadDraft(_sqB);
    int tab = _inning == 1 ? 0 : 1;
    final bool locked = _matchStarted;
    String err = '';

    InputDecoration deco(String label) => InputDecoration(
          labelText: label,
          isDense: true,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
        );

    await showDialog<void>(
      context: context,
      builder: (BuildContext ctx) {
        return StatefulBuilder(
          builder: (BuildContext ctx2, StateSetter ss) {
            final List<TextEditingController> tc = tab == 0 ? _tcA : _tcB;
            final _SquadDraft d = tab == 0 ? dA : dB;
            final int overs = int.tryParse(_tcOvers.text.trim()) ?? _maxOvers;

            void swap(int i, int j) {
              final String t = tc[i].text;
              tc[i].text = tc[j].text;
              tc[j].text = t;
              final bool b = d.bowler[i];
              d.bowler[i] = d.bowler[j];
              d.bowler[j] = b;
              if (d.cap == i) {
                d.cap = j;
              } else if (d.cap == j) {
                d.cap = i;
              }
              if (d.wk == i) {
                d.wk = j;
              } else if (d.wk == j) {
                d.wk = i;
              }
            }

            Widget flag(String label, bool on, VoidCallback? onTap) {
              return GestureDetector(
                onTap: onTap,
                child: Container(
                  width: 30,
                  margin: const EdgeInsets.only(left: 3),
                  padding: const EdgeInsets.symmetric(vertical: 7),
                  decoration: BoxDecoration(
                    color: on ? Pal.amber : Colors.transparent,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                        color: onTap == null ? tint(Pal.dim, 0.4) : tint(Pal.amber, 0.8)),
                  ),
                  child: Center(
                    child: Text(label,
                        style: ts(9.5,
                            color: on ? Colors.black : (onTap == null ? Pal.dim : Pal.ink),
                            w: FontWeight.w900,
                            ls: 0)),
                  ),
                ),
              );
            }

            Widget arrow(IconData ic, VoidCallback? onTap) {
              return InkWell(
                onTap: onTap,
                child: Padding(
                  padding: const EdgeInsets.all(3),
                  child: Icon(ic, size: 16, color: onTap == null ? tint(Pal.dim, 0.4) : Pal.cyan),
                ),
              );
            }

            Widget row(int i) {
              return Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  children: <Widget>[
                    SizedBox(
                      width: 22,
                      child: Text('${i + 1}',
                          style: ts(11, color: i < 2 ? Pal.amber : Pal.dim, w: FontWeight.w900)),
                    ),
                    Expanded(
                      child: SizedBox(
                        height: 34,
                        child: TextField(
                          controller: tc[i],
                          maxLength: 20,
                          style: ts(12),
                          decoration: InputDecoration(
                            counterText: '',
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                          ),
                        ),
                      ),
                    ),
                    flag('C', d.cap == i, () => ss(() => d.cap = i)),
                    flag('WK', d.wk == i, () => ss(() => d.wk = i)),
                    flag('B', d.bowler[i],
                        locked ? null : () => ss(() => d.bowler[i] = !d.bowler[i])),
                    arrow(Icons.arrow_upward,
                        (locked || i == 0) ? null : () => ss(() => swap(i, i - 1))),
                    arrow(Icons.arrow_downward,
                        (locked || i == 10) ? null : () => ss(() => swap(i, i + 1))),
                  ],
                ),
              );
            }

            Widget tabChip(String label, int t) {
              final bool sel = tab == t;
              return Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  label: Text(label, style: ts(10.5, color: sel ? Colors.black : Pal.ink)),
                  selected: sel,
                  selectedColor: Pal.cyan,
                  onSelected: (bool v) => ss(() => tab = t),
                ),
              );
            }

            return Dialog(
              backgroundColor: const Color(0xF2060D18),
              insetPadding: const EdgeInsets.all(8),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640, maxHeight: 360),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Row(children: <Widget>[
                        Expanded(
                          child: Text('MATCH SETUP',
                              style: ts(13, color: Pal.cyan, w: FontWeight.w900, ls: 1.4)),
                        ),
                        InkWell(
                          onTap: () => Navigator.of(ctx2).pop(),
                          child: const Icon(Icons.close, color: Pal.dim),
                        ),
                      ]),
                      const SizedBox(height: 8),
                      Row(children: <Widget>[
                        Expanded(
                          child: SizedBox(
                              height: 40,
                              child: TextField(
                                  controller: _tcBat, style: ts(13), decoration: deco('Team A (bats 1st)'))),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: SizedBox(
                              height: 40,
                              child: TextField(
                                  controller: _tcBowl, style: ts(13), decoration: deco('Team B'))),
                        ),
                        const SizedBox(width: 8),
                        InkWell(
                          onTap: () => ss(() => _tcOvers.text = '${clampI(overs - 1, 1, 50)}'),
                          child: const Icon(Icons.remove_circle_outline, color: Pal.cyan),
                        ),
                        SizedBox(
                          width: 64,
                          height: 40,
                          child: TextField(
                            controller: _tcOvers,
                            keyboardType: TextInputType.number,
                            textAlign: TextAlign.center,
                            inputFormatters: <TextInputFormatter>[
                              FilteringTextInputFormatter.digitsOnly,
                              LengthLimitingTextInputFormatter(2),
                            ],
                            style: ts(14, w: FontWeight.w900),
                            decoration: deco('Overs'),
                          ),
                        ),
                        InkWell(
                          onTap: () => ss(() => _tcOvers.text = '${clampI(overs + 1, 1, 50)}'),
                          child: const Icon(Icons.add_circle_outline, color: Pal.cyan),
                        ),
                      ]),
                      const SizedBox(height: 8),
                      Row(children: <Widget>[
                        tabChip('TEAM A PLAYERS', 0),
                        tabChip('TEAM B PLAYERS', 1),
                      ]),
                      Text(
                          locked
                              ? 'Match in progress: order and bowler flags are locked. Names and C / WK can still be edited.'
                              : '#1 and #2 open the batting; the next number comes in on each wicket. C = captain, WK = keeper, B = bowler.',
                          style: ts(9, color: locked ? Pal.amber : Pal.dim)),
                      const SizedBox(height: 6),
                      for (int i = 0; i < 11; i++) row(i),
                      if (err.isNotEmpty) Text(err, style: ts(11, color: Pal.red)),
                      const SizedBox(height: 6),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: <Widget>[
                                                            
TextButton(
                            onPressed: () {
                              _newMatch();
                              final String e = _applySetup(dA, dB);
                              if (e.isNotEmpty) {
                                ss(() => err = e);
                                return;
                              }
                              Navigator.of(ctx2).pop();
                            },
                            child: const Text('NEW MATCH'),
                          ),
                          const SizedBox(width: 8),
                          FilledButton(
                            onPressed: () {
                              final String e = _applySetup(dA, dB);
                              if (e.isNotEmpty) {
                                ss(() => err = e);
                                return;
                              }
                              Navigator.of(ctx2).pop();
                              Voice.say('Match setup saved.');
                            },
                            child: Text('SAVE',
                                style: ts(12, color: Colors.black, w: FontWeight.w900)),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  String _aiTag(Delivery d) {
    final TrackedDelivery? a = d.ai;
    if (a == null) return '';
    return ' · AI TRACKED ${(a.confidence * 100).round()}%${a.bounceEstimated ? ' (BOUNCE EST.)' : ''}';
  }

  String _drsInfo(Delivery d) {
    if (_mode != AppMode.match) return 'NETS · BALL #${d.id}${_aiTag(d)}';
    final String bat = _striker < _batters.length ? stripTag(_batters[_striker].name) : '-';
    final String bowl = _bowlerIdx < _bowlers.length ? stripTag(_bowlers[_bowlerIdx].name) : '-';
    final String ov = '${_legalBalls ~/ 6}.${_legalBalls % 6}';
    final String left = _pro ? 'UNLIMITED' : '${max(0, _drsFree - _drsUsed)} LEFT';
    return '$bat (BAT) v $bowl (BOWL) · $_teamBat v $_teamBowl · OV $ov/$_maxOvers · '
        'REVIEWS $left${_freeHit ? ' · FREE HIT' : ''}${_aiTag(d)}';
  }


  // --------------------------------------------------------------------------
  //  Build
  // --------------------------------------------------------------------------

  // --------------------------------------------------------------------------
  //  Tier, auto-bowl, multi-cam, video analysis, milestones, profile
  // --------------------------------------------------------------------------

  bool get _pro => widget.athlete.isPro;

  void _setAutoBowl(bool v) {
    _autoBowlTimer?.cancel();
    _autoBowlTimer = null;
    if (v) {
      _autoBowlTimer = Timer.periodic(const Duration(seconds: 4), (Timer t) {
        if (!mounted || _drsOpen || _inFlight != null || _mode != AppMode.practice) return;
        // _launch(); disabled auto bowl
      });
    }
    setState(() => _autoBowl = v);
    Voice.say(v ? 'Auto bowl on.' : 'Auto bowl off.');
  }

  void _onSyncEvent(SyncEvent e) {
    if (!mounted || e.cam == _sync.camNumber) return;
    switch (e.type) {
      case SyncEventType.release:
        _toast('${e.camLabel}: RELEASE');
        if (_inFlight == null && !_drsOpen) {
          final dynamic sp = e.data['speed'];
          _launch(speed: sp is num ? sp.toDouble() : null, fromRemote: true);
        }
        break;
      case SyncEventType.impact:
        _toast('${e.camLabel}: IMPACT');
        break;
      case SyncEventType.highlight:
        _toast('${e.camLabel}: HIGHLIGHT');
        if (_inFlight == null && !_drsOpen) _replay();
        break;
      case SyncEventType.angle:
        final dynamic vi = e.data['view'];
        if (vi is int && vi >= 0 && vi < ViewAngle.values.length) {
          setState(() => _view = ViewAngle.values[vi]);
          _toast('${e.camLabel}: ${ViewAngle.values[vi].shortLabel}');
        }
        break;
    }
  }

  void _syncAction(SyncEventType t) {
    switch (t) {
      case SyncEventType.release:
        if (_inFlight == null) _launch();
        break;
      case SyncEventType.impact:
        _sync.trigger(SyncEventType.impact);
        break;
      case SyncEventType.highlight:
        _sync.trigger(SyncEventType.highlight);
        if (_inFlight == null) _replay();
        break;
      case SyncEventType.angle:
        break;
    }
  }

  Future<void> _openMultiCam() async {
    if (_drsOpen) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: const Color(0xF2060D18),
      constraints: const BoxConstraints(maxWidth: 760),
      builder: (BuildContext ctx) => _MultiCamSheet(
        sync: _sync,
        isPro: _pro,
        defaultName: widget.athlete.name,
        view: _view,
        onAction: _syncAction,
        onView: (ViewAngle v, bool all) {
          setState(() => _view = v);
          if (all) _sync.trigger(SyncEventType.angle, data: <String, dynamic>{'view': v.index});
        },
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _openVideoAnalysis() async {
    if (_drsOpen) return;
    try {
      final XFile? f = await ImagePicker().pickVideo(source: ImageSource.gallery);
      if (f == null || !mounted) return;
      final TrackedDelivery? v = await Navigator.of(context).push<TrackedDelivery>(
        MaterialPageRoute<TrackedDelivery>(
          builder: (BuildContext c) => VideoAnalysisScreen(path: f.path, pitchM: _pitchM),
        ),
      );
      if (v != null && mounted) {
        if (_mode == AppMode.match && _inningsOver) {
          _toast('Innings complete - start the next innings first.');
          return;
        }
        _autoDrsAfterFlight = true;
        _launch(speed: v.speedKmh, tracked: v);
      }
    } catch (_) {
      _toast('Could not open the gallery / video.');
    }
  }

  void _queueMilestone(String badge, {Batter? bat, Bowler? bow}) {
    if (!_pro) return;
    final Athlete a = widget.athlete;
    final String me = a.name.trim().toLowerCase();
    final bool mine = (bat != null && stripTag(bat.name).toLowerCase() == me) ||
        (bow != null && stripTag(bow.name).toLowerCase() == me);
    final String top = _topSpeed == 0 ? '--' : '${_topSpeed.toStringAsFixed(1)} km/h';
    Milestone m;
    if (bat != null) {
      m = Milestone(
        badge: badge,
        team: _teamBat,
        tag: tagOf(bat.name),
        name: stripTag(bat.name),
        age: mine ? '${a.age}' : '--',
        role: mine ? a.role : 'Batter',
        photoPath: mine ? a.photoPath : null,
        line1: '${bat.runs} (${bat.balls})',
        line2: 'SR ${bat.sr.toStringAsFixed(1)}  ·  4s ${bat.fours}  ·  6s ${bat.sixes}',
        topSpeed: top,
      );
    } else {
      final Bowler b = bow!;
      m = Milestone(
        badge: badge,
        team: _teamBowl,
        tag: tagOf(b.name),
        name: stripTag(b.name),
        age: mine ? '${a.age}' : '--',
        role: mine ? a.role : 'Bowler',
        photoPath: mine ? a.photoPath : null,
        line1: '${b.wickets}/${b.runs} (${b.overs} ov)',
        line2: 'ECO ${b.eco.toStringAsFixed(2)}',
        topSpeed: top,
      );
    }
    _milestones.add(m);
    Future<void>.delayed(const Duration(milliseconds: 2400), () {
      if (mounted && !_drsOpen) _showNextMilestone();
    });
  }

  Future<void> _showNextMilestone() async {
    if (_cardOpen || _milestones.isEmpty || !mounted) return;
    _cardOpen = true;
    final Milestone m = _milestones.removeAt(0);
    Voice.say('Milestone! ${m.name}, ${m.badge}.');
    await showDialog<void>(
      context: context,
      barrierColor: Colors.black87,
      builder: (BuildContext ctx) => MilestoneCard(m: m),
    );
    _cardOpen = false;
    if (_milestones.isNotEmpty && mounted) _showNextMilestone();
  }

  Future<void> _editProfile() async {
    final Athlete a = widget.athlete;
    _pcName.text = a.name;
    _pcAge.text = '${a.age}';
    String role = a.role;
    String? photo = a.photoPath;
    await showDialog<void>(
      context: context,
      builder: (BuildContext ctx) {
        return StatefulBuilder(
          builder: (BuildContext ctx2, StateSetter ss) {
            return Dialog(
              backgroundColor: const Color(0xF2060D18),
              insetPadding: const EdgeInsets.all(10),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460, maxHeight: 340),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Text('EDIT PROFILE',
                          style: ts(13, color: Pal.cyan, w: FontWeight.w900, ls: 1.4)),
                      const SizedBox(height: 10),
                      Row(
                        children: <Widget>[
                          GestureDetector(
                            onTap: () async {
                              final String? p = await pickPhotoPath();
                              if (p != null) ss(() => photo = p);
                            },
                            child: profileAvatar(_pcName.text, photo, 30),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: TextField(
                              controller: _pcName,
                              style: ts(13),
                              decoration: InputDecoration(
                                labelText: 'Player name',
                                isDense: true,
                                border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(10)),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: <Widget>[
                          Expanded(
                            flex: 3,
                            child: roleDropdown(role, (String v) => ss(() => role = v)),
                          ),
                          const SizedBox(width: 8),
                          SizedBox(
                            width: 76,
                            child: TextField(
                              controller: _pcAge,
                              keyboardType: TextInputType.number,
                              inputFormatters: <TextInputFormatter>[
                                FilteringTextInputFormatter.digitsOnly,
                                LengthLimitingTextInputFormatter(2),
                              ],
                              style: ts(13),
                              decoration: InputDecoration(
                                labelText: 'Age',
                                isDense: true,
                                border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(10)),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: <Widget>[
                          TextButton(
                            onPressed: () => Navigator.of(ctx2).pop(),
                            child: const Text('CANCEL'),
                          ),
                          const SizedBox(width: 8),
                          FilledButton(
                            onPressed: () {
                              final String n = _pcName.text.trim();
                              setState(() {
                                if (n.isNotEmpty) {
                                  final String old = a.name;
                                  a.name = n;
                                  _renamePlayer(old, n);
                                }
                                a.role = role;
                                a.age = clampI(int.tryParse(_pcAge.text.trim()) ?? a.age, 5, 90);
                                a.photoPath = photo;
                              });
                              saveProfile(a);
                              Navigator.of(ctx2).pop();
                            },
                            child: Text('SAVE',
                                style: ts(12, color: Colors.black, w: FontWeight.w900)),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _dockBtn(IconData icon, String label, Color color, VoidCallback onTap) {
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, size: 20, color: color),
            const SizedBox(height: 2),
            Text(label, style: ts(8, color: color, w: FontWeight.w900, ls: 0.8)),
          ],
        ),
      ),
    );
  }

  /// Permanent quick-action dock (always visible on the HUD after login).
  Widget _buildDock() {
    final int left = max(0, _drsFree - _drsUsed);
    final bool counted = _mode == AppMode.match && !_pro;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      decoration: panelDeco(radius: 16, border: tint(Pal.amber, 0.6)),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          StreamBuilder<SyncStatus>(
            stream: _sync.statusStream,
            initialData: _sync.status,
            builder: (BuildContext c, AsyncSnapshot<SyncStatus> snap) {
              final bool live = _sync.isActive;
              final String lbl =
                  live ? '${_sync.camLabel} · ${_sync.deviceCount}' : (_pro ? '10-CAM' : '2-CAM');
              return _dockBtn(live ? Icons.hub : Icons.hub_outlined, lbl,
                  live ? Pal.green : Pal.cyan, _openMultiCam);
            },
          ),
          _dockBtn(Icons.video_library, 'VIDEO', Pal.amber, _openVideoAnalysis),
          _dockBtn(Icons.gavel, counted ? 'DRS $left/$_drsFree' : 'DRS', Pal.green, _openDrs),
            _dockBtn(_voiceListening ? Icons.mic : Icons.mic_none, _voiceListening ? 'LIVE MIC' : 'VOICE', _voiceListening ? Pal.red : Pal.cyan, _toggleVoiceScoring),
            _dockBtn(Icons.analytics, 'REPORT', Pal.green, _openAiReport),
            _dockBtn(Icons.grid_view, 'MIXER', Pal.amber, _openVisionMixer),
            _dockBtn(Icons.undo, "UNDO", Pal.cyan, _undoLastBall),
        ],
      )),
    );
  }

  @override
  Widget build(BuildContext context) {
    final Size _sz = MediaQuery.of(context).size;
    if (_sz.height > 0) _screenAspect = _sz.width / _sz.height;
    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: Colors.black,
      drawerEnableOpenDragGesture: false,
      drawer: _buildDrawer(),
      body: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          _buildBackdrop(),
          const IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: <Color>[
                    Color(0x99000000),
                    Color(0x00000000),
                    Color(0x00000000),
                    Color(0xAA000000),
                  ],
                  stops: <double>[0.0, 0.22, 0.68, 1.0],
                ),
              ),
            ),
          ),
          IgnorePointer(
            child: AnimatedBuilder(
              animation: _pulseCtl,
              builder: (BuildContext c, Widget? w) => CustomPaint(
                painter: CalibrationPainter(_pulseCtl.value, _yards),
                size: Size.infinite,
              ),
            ),
          ),
          IgnorePointer(
            child: CustomPaint(
              painter: TracerPainter(
                d: _cur,
                path: _path,
                view: _view,
                pitchM: _pitchM,
                anim: _traceCtl,
              ),
              size: Size.infinite,
            ),
          ),
          SafeArea(
            minimum: const EdgeInsets.fromLTRB(6, 4, 6, 4),
            child: Stack(
              children: <Widget>[
                Positioned(top: 0, left: 0, right: 0, child: _buildTopBar()),
                Positioned(
                    top: 52, left: 0, right: 0, child: Center(child: _buildChips())),
                Positioned(top: 54, left: 0, child: _buildTelemetry()),
                Positioned(top: 54, right: 0, child: _buildControls()),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: _mode == AppMode.match
                      ? _buildScoreboardWithAi()
                      : Padding(
                          padding: const EdgeInsets.only(left: 150),
                          child: Center(child: _buildCoachBanner()),
                        ),
                ),
                Positioned(
                  left: 0,
                  bottom: _mode == AppMode.match ? 120 : 8,
                  child: _buildDock(),
                ),
                Positioned.fill(child: _buildCelebration()),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBackdrop() {
    final CameraController? c = _cam;
    if (_camReady && c != null && c.value.isInitialized) {
      double ar = c.value.aspectRatio;
      if (ar <= 0) ar = 16 / 9;
      if (ar < 1) ar = 1 / ar;
      return SizedBox.expand(
        child: ClipRect(
          child: FittedBox(
            fit: BoxFit.cover,
            child: SizedBox(width: ar * 1000, height: 1000, child: CameraPreview(c)),
          ),
        ),
      );
    }
    return SizedBox.expand(child: CustomPaint(painter: TurfPainter()));
  }

  Widget _chip(String text, Color col, {VoidCallback? onTap}) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 3),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: panelDeco(radius: 14, border: tint(col, 0.8)),
        child: Text(text, style: ts(9.5, color: col, w: FontWeight.w900, ls: 1)),
      ),
    );
  }

  Widget _buildChips() {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        ValueListenableBuilder<String>(
          valueListenable: _radarStatus,
          builder: (BuildContext c, String v, Widget? w) {
            final Color col = !_detect
                ? Pal.dim
                : (v.contains('LOCKED')
                    ? Pal.green
                    : (v.contains('TRACK')
                        ? Pal.amber
                        : (v.contains('REJECT') || v.contains('SHAKE')
                            ? Pal.red
                            : (v.contains('WARM') || v.contains('CALIBRAT') ? Pal.dim : Pal.cyan))));
            return _chip(_detect ? v : 'RADAR OFF', col, onTap: () => _setDetect(!_detect));
          },
        ),
        if (_awaiting != null && _mode == AppMode.match)
          _chip('TAP RUNS TO SCORE', Pal.amber),
        if (_replaying) _chip('REPLAY 0.3x', Pal.purple),
        if (_freeHit && _mode == AppMode.match) _chip('FREE HIT', Pal.purple),
        if (_inningsOver && _mode == AppMode.match)
          _chip('INNINGS OVER · TAP', Pal.amber, onTap: _showInningsSummary),
      ],
    );
  }

  // --------------------------------------------------------------------------
  //  Top bar
  // --------------------------------------------------------------------------

  Widget _iconBtn(IconData icon, VoidCallback onTap, {Color color = Pal.cyan}) {
    return IconButton(
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
      icon: Icon(icon, color: color, size: 20),
      onPressed: onTap,
    );
  }

  Widget _buildTopBar() {
    return Container(
      height: 46,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: panelDeco(radius: 14),
      child: Row(
        children: <Widget>[
          InkWell(
            borderRadius: BorderRadius.circular(20),
            onTap: () => _scaffoldKey.currentState?.openDrawer(),
            child: const Padding(
              padding: EdgeInsets.all(6),
              child: Icon(Icons.account_circle, color: Pal.cyan, size: 26),
            ),
          ),
          const SizedBox(width: 4),
          Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text('CRICPRISM', style: ts(13, w: FontWeight.w900, ls: 1.6)),
              Text(
                  '${_camReady ? 'LIVE CAM' : 'TURF SIM'} · ${_yards.toStringAsFixed(1)} yd',
                  style: ts(8, color: _camReady ? Pal.green : Pal.amber, ls: 1)),
            ],
          ),
          const SizedBox(width: 10),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: <Widget>[
                  _selector<ViewAngle>(
                    icon: Icons.videocam,
                    title: 'VIEW ANGLE',
                    items: ViewAngle.values,
                    current: _view,
                    shortOf: (ViewAngle v) => v.shortLabel,
                    labelOf: (ViewAngle v) => v.label,
                    onPick: (ViewAngle v) => setState(() => _view = v),
                  ),
                  const SizedBox(width: 6),
                  _selector<BallWear>(
                    icon: Icons.sports_baseball,
                    title: 'BALL WEAR',
                    items: BallWear.values,
                    current: _wear,
                    shortOf: (BallWear v) => v.label.toUpperCase(),
                    labelOf: (BallWear v) => v.label,
                    onPick: (BallWear v) => setState(() => _wear = v),
                  ),
                  const SizedBox(width: 6),
                  _selector<PitchCond>(
                    icon: Icons.landscape,
                    title: 'PITCH',
                    items: PitchCond.values,
                    current: _pitch,
                    shortOf: (PitchCond v) => v.label.toUpperCase(),
                    labelOf: (PitchCond v) => v.label,
                    onPick: (PitchCond v) => setState(() => _pitch = v),
                  ),
                ],
              ),
            ),
          ),
          _iconBtn(Icons.tune, _openSettings),
          _iconBtn(Icons.insights, _openAnalytics, color: Pal.amber),
          if (_mode == AppMode.match) _iconBtn(Icons.edit_note, _openEditor),
          _iconBtn(
            Voice.enabled ? Icons.volume_up : Icons.volume_off,
            () {
              setState(() => Voice.enabled = !Voice.enabled);
              if (!Voice.enabled) Voice.stop();
            },
            color: Voice.enabled ? Pal.cyan : Pal.dim,
          ),
          const SizedBox(width: 4),
          _buildModeToggle(),
        ],
      ),
    );
  }

  Widget _selector<T>({
    required IconData icon,
    required String title,
    required List<T> items,
    required T current,
    required String Function(T) shortOf,
    required String Function(T) labelOf,
    required ValueChanged<T> onPick,
  }) {
    return PopupMenuButton<T>(
      tooltip: title,
      color: const Color(0xF2101B2C),
      onSelected: onPick,
      itemBuilder: (BuildContext ctx) => items
          .map<PopupMenuEntry<T>>((T e) => PopupMenuItem<T>(
                value: e,
                child: Row(
                  children: <Widget>[
                    Icon(
                      e == current ? Icons.radio_button_checked : Icons.radio_button_off,
                      size: 16,
                      color: Pal.cyan,
                    ),
                    const SizedBox(width: 8),
                    Text(labelOf(e), style: ts(13)),
                  ],
                ),
              ))
          .toList(),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: panelDeco(radius: 18),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, size: 15, color: Pal.cyan),
            const SizedBox(width: 6),
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(title, style: ts(7.5, color: Pal.dim, ls: 1)),
                Text(shortOf(current), style: ts(10.5, w: FontWeight.w800)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildModeToggle() {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: panelDeco(radius: 20),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          _modeBtn('MATCH', AppMode.match),
          _modeBtn('PRACTICE', AppMode.practice),
        ],
      ),
    );
  }

  Widget _modeBtn(String label, AppMode m) {
    final bool sel = _mode == m;
    return GestureDetector(
      onTap: () => _setMode(m),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          color: sel ? Pal.cyan : Colors.transparent,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Text(label,
            style: ts(10.5, color: sel ? Colors.black : Pal.ink, w: FontWeight.w800)),
      ),
    );
  }

  // --------------------------------------------------------------------------
  //  Telemetry HUD (top-left)
  // --------------------------------------------------------------------------

  Color _scoreColor(int s) {
    if (s >= 80) return Pal.green;
    if (s >= 60) return Pal.cyan;
    if (s >= 40) return Pal.amber;
    return Pal.red;
  }

  Widget _buildTelemetry() {
    return AnimatedBuilder(
      animation: _traceCtl,
      builder: (BuildContext context, Widget? child) {
        final Delivery? d = _cur;
        final double t = _traceCtl.value;
        final bool bounced = d != null && t >= d.bounceFrac;
        final bool swung = d != null && t >= 0.25;
        final bool done = d != null && t >= 0.99;
        final double shown =
            d == null ? 0 : d.speed * Curves.easeOut.transform(clampD(t / 0.14, 0, 1));
        String v(bool ok, String Function(Delivery) f) => (ok && d != null) ? f(d) : '--';

        return Container(
          width: 208,
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
          decoration: panelDeco(radius: 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Row(
                children: <Widget>[
                  const Icon(Icons.radar, size: 12, color: Pal.cyan),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text('SPEED RADAR · TELEMETRY',
                        style: ts(8, color: Pal.cyan, ls: 1.0, w: FontWeight.w800)),
                  ),
                  Text(
                      d == null
                          ? ''
                          : (d.ai != null
                              ? 'AI ${(d.ai!.confidence * 100).round()}%'
                              : (d.measured ? 'OPTICAL' : 'SIM')),
                      style: ts(7.5, color: d != null && d.measured ? Pal.green : Pal.amber,
                          w: FontWeight.w900)),
                ],
              ),
              SizedBox(
                height: 70,
                child: Stack(
                  children: <Widget>[
                    Positioned.fill(child: CustomPaint(painter: SpeedoPainter(shown))),
                    Align(
                      alignment: const Alignment(0, 0.95),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text(d == null ? '--' : shown.round().toString(),
                              style: ts(26, color: Pal.cyan, w: FontWeight.w900, ls: 0)),
                          Text('KM/H', style: ts(8, color: Pal.dim, ls: 1.5)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Row(children: <Widget>[
                _stat('PITCH SPEED',
                    v(bounced, (Delivery x) => '${x.pitchSpeed.round()} km/h'), Pal.ink),
                _stat('LENGTH', v(bounced, (Delivery x) => x.length.label), Pal.amber),
              ]),
              Row(children: <Widget>[
                _stat('LINE', v(bounced, (Delivery x) => x.line.label), Pal.ink),
                _stat('SWING', v(swung, (Delivery x) => x.swingLabel), Pal.cyan),
              ]),
              Row(children: <Widget>[
                _stat('SEAM DEV', v(bounced, (Delivery x) => x.seamLabel), Pal.ink),
                _stat('COACH', v(done, (Delivery x) => '${x.coach}/100'),
                    done && d != null ? _scoreColor(d.coach) : Pal.ink),
              ]),
            ],
          ),
        );
      },
    );
  }

  Widget _stat(String label, String value, Color color) {
    return Expanded(
      child: Container(
        margin: const EdgeInsets.all(2),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        decoration: BoxDecoration(
          color: tint(Colors.white, 0.06),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(label, style: ts(7.5, color: Pal.dim, ls: 1)),
            const SizedBox(height: 2),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(value, style: ts(12.5, color: color, w: FontWeight.w800)),
            ),
          ],
        ),
      ),
    );
  }

  // --------------------------------------------------------------------------
  //  Quick controls (right side)
  // --------------------------------------------------------------------------

  Widget _buildControls() {
    final bool match = _mode == AppMode.match;
    return SizedBox(
      width: 108,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (match) ...<Widget>[
              Row(children: <Widget>[
          _qBtn('0', Pal.dim, () => _score(const BallOutcome(runs: 0))),
          _qBtn('1', const Color(0xFF4DA3FF), () => _score(const BallOutcome(runs: 1))),
        ]),
        Row(children: <Widget>[
          _qBtn('2', Pal.cyan, () => _score(const BallOutcome(runs: 2))),
          _qBtn('3', const Color(0xFF38BDF8), () => _score(const BallOutcome(runs: 3))),
        ]),
        Row(children: <Widget>[
          _qBtn('4', Pal.green, () => _score(const BallOutcome(runs: 4))),
          _qBtn('6', Pal.purple, () => _score(const BallOutcome(runs: 6))),
        ]),
        Row(children: <Widget>[
          _qBtn('WD+', Pal.amber, () => _openExtraPicker(isWide: true)),
          _qBtn('NB+', Pal.red, () => _openExtraPicker(isWide: false)),
        ]),
        Row(children: <Widget>[
          _qBtn('OUT', Pal.red, () => _score(BallOutcome.wicketBall)),
          _qBtn(_voiceListening ? 'STOP' : 'MIC', _voiceListening ? Pal.red : Pal.cyan, _toggleVoiceScoring),
        ]),
              Row(children: <Widget>[
                _qBtn('BOWL', Pal.cyan, () => _toast("Camera se real ball fenkein")),
                _qBtn('REPLAY', Pal.purple, _replay, small: true),
              ]),
            ] else ...<Widget>[
              Row(children: <Widget>[
                _qBtn('BOWL', Pal.cyan, () => _toast("Camera se real ball fenkein")),
                _qBtn(_autoBowl ? 'AUTO: ON' : 'AUTO: OFF', _autoBowl ? Pal.green : Pal.dim,
                    () => _setAutoBowl(!_autoBowl),
                    small: true),
              ]),
              Row(children: <Widget>[
                _qBtn('REPLAY', Pal.purple, _replay, small: true),
                _qBtn('DRS', Pal.amber, _openDrs),
              ]),
              Row(children: <Widget>[
                _qBtn('STATS', Pal.green, _openAnalytics, small: true),
              ]),
            ],
          ],
        ),
      ),
    );
  }

  Widget _qBtn(String label, Color color, VoidCallback onTap, {bool small = false}) {
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.all(2),
        child: Material(
          color: tint(color, 0.22),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(color: tint(color, 0.85), width: 1.2),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: onTap,
            child: SizedBox(
              height: 32,
              child: Center(
                child: Text(label,
                    style: ts(small ? 9.5 : 14, color: color, w: FontWeight.w900, ls: 0.4)),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // --------------------------------------------------------------------------
  //  Match scoreboard
  // --------------------------------------------------------------------------

  final List<_ScoreSnap> _undoStack = <_ScoreSnap>[];

  void _pushUndo() {
    if (_inningsOver || _batters.isEmpty || _bowlers.isEmpty) return;
    _undoStack.add(_ScoreSnap(
      inning: _inning, target: _target, inningsOver: _inningsOver,
      summaryOpen: _summaryOpen, freeHit: _freeHit, extras: _extras,
      firstSummary: _firstSummary,
      drsSeen: Set<int>.from(_drsSeen),
      batters: _batters.map(_ScoreSnap.cpBat).toList(),
      bowlers: _bowlers.map(_ScoreSnap.cpBowl).toList(),
      striker: _striker, nonStriker: _nonStriker, nextIn: _nextIn,
      teamRuns: _teamRuns, teamWkts: _teamWkts, legalBalls: _legalBalls,
      bowlerIdx: _bowlerIdx,
      over: List<BallDot>.from(_over),
      overDone: _overDone, maxOvers: _maxOvers, drsUsed: _drsUsed,
    ));
    if (_undoStack.length > 30) _undoStack.removeAt(0);
  }

  void _undoLastBall() {
    if (_undoStack.isEmpty) {
      _toast('Undo ke liye koi pichhli ball nahi hai.');
      return;
    }
    final _ScoreSnap s = _undoStack.removeLast();
    setState(() {
      _inning = s.inning; _target = s.target; _inningsOver = s.inningsOver;
      _summaryOpen = s.summaryOpen; _freeHit = s.freeHit; _extras = s.extras;
      _firstSummary = s.firstSummary;
      _drsSeen..clear()..addAll(s.drsSeen);
      _batters = s.batters.map(_ScoreSnap.cpBat).toList();
      _bowlers = s.bowlers.map(_ScoreSnap.cpBowl).toList();
      _striker = s.striker; _nonStriker = s.nonStriker; _nextIn = s.nextIn;
      _teamRuns = s.teamRuns; _teamWkts = s.teamWkts; _legalBalls = s.legalBalls;
      _bowlerIdx = s.bowlerIdx;
      _over..clear()..addAll(s.over);
      _overDone = s.overDone; _maxOvers = s.maxOvers; _drsUsed = s.drsUsed;
    });
    _toast('Undo: $_teamRuns/$_teamWkts (${_legalBalls ~/ 6}.${_legalBalls % 6})');
  }

  final VisionMixerCloud _mixer = VisionMixerCloud();
  final ClipUploadQueue _clipQueue = ClipUploadQueue();
  late final CameraNodeBridge _nodeBridge = CameraNodeBridge(
    mixer: _mixer,
    queue: _clipQueue,
    getCam: () => _cam,
    getClient: () => SupabaseBoot.client,
    pauseStream: () async {
      final CameraController? c = _cam;
      if (c != null && c.value.isInitialized && c.value.isStreamingImages) {
        await c.stopImageStream();
      }
    },
  );
  bool _bridgeAttached = false;

  Future<void> _openVisionMixer() async {
    if (SupabaseBoot.isConfigured && SupabaseBoot.client == null) {
      try {
        await SupabaseBoot.ensureInitialized().timeout(const Duration(seconds: 5));
      } catch (_) {}
    }
    if (!_bridgeAttached) {
      _bridgeAttached = true;
      _nodeBridge.attach();
    }
    if (!mounted) return;
    await showVisionMixerSheet(
      context,
      mixer: _mixer,
      client: SupabaseBoot.client,
      configured: SupabaseBoot.isConfigured,
      queue: _clipQueue,
      bridge: _nodeBridge,
      camReady: _cam?.value.isInitialized == true,
      scoreLine: '$_teamBat $_teamRuns/$_teamWkts (${_legalBalls ~/ 6}.${_legalBalls % 6})',
    );
  }

  void _openAiReport() {
    final List<ReportBatter> rBat = _batters.map((Batter b) => ReportBatter(
      name: b.name, runs: b.runs, balls: b.balls,
      fours: b.fours, sixes: b.sixes, out: b.out,
    )).toList();
    final List<ReportBowler> rBowl = _bowlers.map((Bowler bw) => ReportBowler(
      name: bw.name, runs: bw.runs, wickets: bw.wickets, legalBalls: bw.legalBalls,
    )).toList();
    final List<ReportBall> rBalls = _history.map((Delivery d) {
      final String z;
      final double baseP;
      switch (d.length) {
        case PitchLength.yorker: z = 'YORKER'; baseP = 0.14; break;
        case PitchLength.full: z = 'FULL'; baseP = 0.33; break;
        case PitchLength.good: z = 'GOOD'; baseP = 0.57; break;
        case PitchLength.shortPitch: z = 'SHORT'; baseP = 0.79; break;
        case PitchLength.bouncer: z = 'SHORT'; baseP = 0.90; break;
      }
      final double jit = ((d.id % 5) - 2) * 0.015;
      final double lx = (d.bounceX / 0.85).clamp(-0.9, 0.9).toDouble();
      return ReportBall(
        runs: d.runs, outcome: d.outcome,
        isWicket: d.outcome == 'W',
        isWide: d.outcome.startsWith('WD'),
        isNoBall: d.outcome.startsWith('NB'),
        pitchNorm: (baseP + jit).clamp(0.04, 0.96).toDouble(),
        lineNorm: lx, shotAngle: d.shotAngle,
        speedKmh: d.speed > 0 ? d.speed : null, lengthZone: z,
      );
    }).toList();
    showAiMatchReport(
      context,
      battingTeam: '$_teamBat', bowlingTeam: '$_teamBowl',
      teamRuns: _teamRuns, teamWkts: _teamWkts,
      legalBalls: _legalBalls, extras: _extras,
      isSecondInnings: _inning == 2,
      target: _inning == 2 ? _target : null,
      batters: rBat, bowlers: rBowl, balls: rBalls,
    );
  }

  Widget _buildScoreboardWithAi() {
    final AiWinPrediction pred = AiMatchBrain.predict(
      runs: _teamRuns,
      wickets: _teamWkts,
      ballsBowled: _legalBalls,
      totalBalls: _maxOvers * 6,
      isSecondInnings: _inning == 2,
      target: _inning == 2 ? _target : null,
    );
    final String strikerName = _batters.isNotEmpty ? _batters[_striker].name : 'Batter';
    final String bowlerName =
        _bowlers.isNotEmpty ? _bowlers[_bowlerIdx].name : 'Bowler';
    final String comm = _over.isNotEmpty
        ? AiMatchBrain.generateCommentary(
            event: _over.last.label,
            batter: strikerName,
            bowler: bowlerName,
            runsNeeded: _inning == 2 ? max(0, _target - _teamRuns) : null,
            ballsLeft: max(0, _maxOvers * 6 - _legalBalls),
            seed: _legalBalls + _teamRuns + _over.length,
          )
        : (_legalBalls == 0
            ? 'AI Match Brain active — Tap for full insights & tactics'
            : 'Naya over: $bowlerName attack par • ${pred.tacticalTip}');

    final int batFlex = pred.battingWinPct.round().clamp(1, 99).toInt();
    final int bowlFlex = (100 - batFlex).clamp(1, 99).toInt();
    final Color pCol = pred.pressureLevel == 'EXTREME'
        ? const Color(0xFFFF4D4F)
        : (pred.pressureLevel == 'HIGH'
            ? const Color(0xFFFFA940)
            : const Color(0xFF00E5A0));

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        GestureDetector(
          onTap: () {
            showDialog<void>(
              context: context,
              builder: (BuildContext ctx) => Dialog(
                backgroundColor: Colors.transparent,
                insetPadding:
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 460),
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        AiMatchHudCard(
                          battingTeam: '$_teamBat',
                          bowlingTeam: '$_teamBowl',
                          runs: _teamRuns,
                          wickets: _teamWkts,
                          ballsBowled: _legalBalls,
                          totalBalls: _maxOvers * 6,
                          isSecondInnings: _inning == 2,
                          target: _inning == 2 ? _target : null,
                          lastCommentary: comm,
                        ),
                        Row(mainAxisAlignment: MainAxisAlignment.center, children: <Widget>[
                          TextButton.icon(
                            onPressed: () { Navigator.of(ctx).pop(); _openAiReport(); },
                            icon: const Icon(Icons.analytics, color: Color(0xFF38BDF8), size: 16),
                            label: const Text('FULL REPORT', style: TextStyle(color: Color(0xFF38BDF8), fontWeight: FontWeight.w800)),
                          ),
                          TextButton(
                            onPressed: () => Navigator.of(ctx).pop(),
                            child: const Text('CLOSE', style: TextStyle(color: Colors.white70, fontWeight: FontWeight.w700)),
                          ),
                        ]),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
          child: Container(
            height: 26,
            margin: const EdgeInsets.only(bottom: 4),
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: const Color(0xEE081224),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0x6638BDF8), width: 1),
            ),
            child: Row(
              children: <Widget>[
                const Icon(Icons.auto_awesome,
                    color: Color(0xFF38BDF8), size: 13),
                const SizedBox(width: 4),
                const Text(
                  'AI WIN',
                  style: TextStyle(
                    color: Color(0xFF38BDF8),
                    fontSize: 9.5,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 0.6,
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  '$_teamBat ${pred.battingWinPct.toStringAsFixed(0)}%',
                  style: const TextStyle(
                    color: Color(0xFF00E5A0),
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(width: 5),
                SizedBox(
                  width: 54,
                  height: 6,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: Row(
                      children: <Widget>[
                        Expanded(
                          flex: batFlex,
                          child: Container(color: const Color(0xFF00E5A0)),
                        ),
                        Expanded(
                          flex: bowlFlex,
                          child: Container(color: const Color(0xFFF59E0B)),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 5),
                Text(
                  '${pred.bowlingWinPct.toStringAsFixed(0)}% $_teamBowl',
                  style: const TextStyle(
                    color: Color(0xFFF59E0B),
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                  decoration: BoxDecoration(
                    color: const Color(0xFF132238),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: pCol, width: 0.8),
                  ),
                  child: Text(
                    pred.pressureLevel,
                    style: TextStyle(
                      color: pCol,
                      fontSize: 8.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '🎙️ $comm',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Color(0xFFE2E8F0),
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        _buildScoreboard(),
      ],
    );
  }

  Widget _buildScoreboard() {
    final Bowler b = _bowlers[_bowlerIdx];
    final Batter st = _batters[_striker];
    final Batter ns = _batters[_nonStriker];
    final String overs = '${_legalBalls ~/ 6}.${_legalBalls % 6}/$_maxOvers';
    final double crr = _legalBalls == 0 ? 0.0 : _teamRuns * 6.0 / _legalBalls;
    final int legalInOver = _over.where((BallDot x) => !x.label.startsWith('Wd') && !x.label.startsWith('Nb')).length;
    final int hollow = max(0, 6 - legalInOver);

    Widget divider() => Container(
        width: 1,
        margin: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
        color: tint(Pal.cyan, 0.25));

    return Container(
      height: 84,
      padding: const EdgeInsets.fromLTRB(10, 4, 10, 4),
      decoration: BoxDecoration(
        gradient: const LinearGradient(colors: <Color>[Color(0xEE0B1B33), Color(0xEE050B16)]),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: tint(Pal.cyan, 0.35)),
      ),
      child: Row(
        children: <Widget>[
          Container(
            width: 4,
            margin: const EdgeInsets.symmetric(vertical: 8),
            decoration:
                BoxDecoration(color: Pal.amber, borderRadius: BorderRadius.circular(2)),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 26,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text('$_teamBat v $_teamBowl · INN $_inning', style: ts(9, color: Pal.dim, ls: 1)),
                ),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text('$_teamRuns', style: ts(30, w: FontWeight.w900, ls: 0)),
                      Text('/$_teamWkts',
                          style: ts(18, color: Pal.amber, w: FontWeight.w800, ls: 0)),
                    ],
                  ),
                ),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                      _inningsOver
                          ? 'INNINGS OVER'
                          : (_inning == 2
                              ? 'NEED ${max(0, _target - _teamRuns)} OFF ${max(0, _maxOvers * 6 - _legalBalls)}'
                              : '$overs OV · CRR ${crr.toStringAsFixed(2)}'),
                      style: ts(9.5, color: Pal.cyan, w: FontWeight.w800)),
                ),
              ],
            ),
          ),
          divider(),
          Expanded(
            flex: 42,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                _batterRow(st, true),
                const SizedBox(height: 6),
                _batterRow(ns, false),
              ],
            ),
          ),
          divider(),
          Expanded(
            flex: 26,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      const Icon(Icons.sports_baseball, size: 12, color: Pal.red),
                      const SizedBox(width: 4),
                      Text(b.name, style: ts(12, w: FontWeight.w800)),
                    ],
                  ),
                ),
                const SizedBox(height: 3),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text('${b.overs} - ${b.runs} - ${b.wickets}',
                      style: ts(17, w: FontWeight.w900, ls: 0.5)),
                ),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text('O-R-W · ECO ${b.eco.toStringAsFixed(2)}',
                      style: ts(9.5, color: Pal.amber, w: FontWeight.w800)),
                ),
              ],
            ),
          ),
          divider(),
          Expanded(
            flex: 34,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(_overDone ? 'OVER COMPLETE' : 'THIS OVER',
                    style: ts(8.5, color: Pal.dim, ls: 1.2)),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 4,
                  runSpacing: 3,
                  children: <Widget>[
                    ..._over.map((BallDot x) => _ballDot(x)),
                    ...List<Widget>.generate(hollow, (int i) => _ballDot(null)),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _batterRow(Batter b, bool onStrike) {
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerLeft,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(onStrike ? Icons.sports_cricket : Icons.circle_outlined,
              size: 12, color: onStrike ? Pal.amber : Pal.dim),
          const SizedBox(width: 4),
          Text('${b.name}${onStrike && !b.out ? '*' : ''}${b.out ? ' †' : ''}',
              style: ts(12, w: onStrike ? FontWeight.w900 : FontWeight.w600)),
          const SizedBox(width: 8),
          Text('${b.runs}', style: ts(16, w: FontWeight.w900, ls: 0)),
          const SizedBox(width: 3),
          Text('(${b.balls})', style: ts(10, color: Pal.dim)),
          const SizedBox(width: 8),
          Text('4s ${b.fours} · 6s ${b.sixes}', style: ts(10, color: Pal.cyan)),
          const SizedBox(width: 8),
          Text('SR ${b.sr.toStringAsFixed(1)}',
              style: ts(10, color: Pal.amber, w: FontWeight.w800)),
        ],
      ),
    );
  }

  Widget _ballDot(BallDot? b) {
    return Container(
      width: 22,
      height: 22,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: b?.color ?? Colors.transparent,
        border: Border.all(
            color: b == null ? tint(Pal.dim, 0.5) : tint(Colors.white, 0.5), width: 1),
      ),
      alignment: Alignment.center,
      child: b == null
          ? null
          : Text(b.label,
              style: ts(b.label.length > 1 ? 8.5 : 11, w: FontWeight.w900, ls: 0)),
    );
  }

  // --------------------------------------------------------------------------
  //  Practice coach banner
  // --------------------------------------------------------------------------

  Widget _buildCoachBanner() {
    return AnimatedBuilder(
      animation: _traceCtl,
      builder: (BuildContext context, Widget? child) {
        final Delivery? d = _cur;
        final Delivery? dd = (d != null && _traceCtl.value >= 0.99) ? d : null;
        final int score = dd?.coach ?? 0;
        final Color col = dd == null ? Pal.dim : _scoreColor(score);
        final String tip = dd != null
            ? dd.tip
            : (d == null
                ? 'Bowl at the camera or tap BOWL - the coach scores every ball on speed, line and length.'
                : 'Analysing delivery...');
        return Container(
          constraints: const BoxConstraints(maxWidth: 520),
          padding: const EdgeInsets.all(10),
          decoration: panelDeco(radius: 16, border: tint(col, 0.7)),
          child: Row(
            children: <Widget>[
              SizedBox(
                width: 50,
                height: 50,
                child: Stack(
                  alignment: Alignment.center,
                  children: <Widget>[
                    SizedBox(
                      width: 50,
                      height: 50,
                      child: CircularProgressIndicator(
                        value: score / 100.0,
                        strokeWidth: 4.5,
                        color: col,
                        backgroundColor: tint(Colors.white, 0.1),
                      ),
                    ),
                    Text(dd == null ? '--' : '$score',
                        style: ts(16, color: col, w: FontWeight.w900, ls: 0)),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text('AI BOWLING COACH · COACH SCORE',
                        style: ts(9, color: Pal.cyan, w: FontWeight.w800, ls: 1.2)),
                    const SizedBox(height: 3),
                    Text(tip,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: ts(12.5, w: FontWeight.w600, ls: 0.1)),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  // --------------------------------------------------------------------------
  //  Celebration banner
  // --------------------------------------------------------------------------

  Widget _buildCelebration() {
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: _celebCtl,
        builder: (BuildContext context, Widget? child) {
          final double t = _celebCtl.value;
          if (t <= 0.0 || t >= 1.0) return const SizedBox.shrink();
          final double pop = Curves.elasticOut.transform(clampD(t / 0.35, 0, 1));
          final double fade = t < 0.78 ? 1.0 : clampD(1 - (t - 0.78) / 0.22, 0, 1);
          return Align(
            alignment: const Alignment(0, -0.25),
            child: Opacity(
              opacity: fade,
              child: Transform.scale(
                scale: 0.4 + 0.6 * pop,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 12),
                  decoration: BoxDecoration(
                    color: tint(_celebColor, 0.28),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: _celebColor, width: 2),
                    boxShadow: <BoxShadow>[
                      BoxShadow(color: tint(_celebColor, 0.6), blurRadius: 30, spreadRadius: 2),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(_celebText,
                          style: ts(44, color: _celebColor, w: FontWeight.w900, ls: 4)),
                      if (_celebSub.isNotEmpty)
                        Text(_celebSub, style: ts(16, w: FontWeight.w800, ls: 2)),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  // --------------------------------------------------------------------------
  //  Athlete profile drawer
  // --------------------------------------------------------------------------

  Widget _buildDrawer() {
    final Athlete a = widget.athlete;
    final String avg = _count == 0 ? '--' : (_scoreSum / _count).toStringAsFixed(0);
    return Drawer(
      width: 340,
      backgroundColor: const Color(0xF2070E19),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  GestureDetector(
                    onTap: () async {
                      final String? p = await pickPhotoPath();
                      if (p != null && mounted) {
                        setState(() => a.photoPath = p);
                        saveProfile(a);
                      }
                    },
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: <Widget>[
                        profileAvatar(a.name, a.photoPath, 26),
                        const Positioned(
                          right: -2,
                          bottom: -2,
                          child: Icon(Icons.add_a_photo, size: 14, color: Pal.amber),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(a.name, style: ts(17, w: FontWeight.w800)),
                        const SizedBox(height: 2),
                        Text('${a.role} · Age ${a.age}',
                            style: ts(10.5, color: Pal.cyan, w: FontWeight.w700)),
                        Text(a.email,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ts(9, color: Pal.dim)),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, color: Pal.dim),
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: <Widget>[
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _editProfile,
                      icon: const Icon(Icons.edit, size: 14),
                      label: Text('EDIT PROFILE', style: ts(10, w: FontWeight.w800)),
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: widget.onLogout,
                    child: Text(a.isGuest ? 'EXIT' : 'LOG OUT',
                        style: ts(10, color: Pal.red, w: FontWeight.w800)),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: panelDeco(
                    radius: 12, border: a.isPro ? tint(Pal.amber, 0.9) : null),
                child: Row(
                  children: <Widget>[
                    Icon(Icons.workspace_premium,
                        color: a.isPro ? Pal.amber : Pal.dim, size: 24),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(a.isPro ? 'PRO TIER' : 'FREE TIER',
                              style: ts(12,
                                  color: a.isPro ? Pal.amber : Pal.ink,
                                  w: FontWeight.w900,
                                  ls: 1.2)),
                          Text(
                              a.isPro
                                  ? '10-cam sync · TV DRS · milestone cards'
                                  : 'Radar · BOWL/AUTO · 2-cam · 3 DRS',
                              style: ts(8.5, color: Pal.dim)),
                        ],
                      ),
                    ),
                    Switch(
                      value: a.isPro,
                      thumbColor: WidgetStateProperty.resolveWith<Color>(
                          (Set<WidgetState> st) =>
                              st.contains(WidgetState.selected) ? Pal.amber : Pal.dim),
                      onChanged: (bool v) {
                        setState(() => a.isPro = v);
                        saveProfile(a);
                        if (!v && _sync.role == SyncRole.host && _sync.deviceCount > 2) {
                          _sync.stop();
                          _toast('Multi-cam stopped: Free tier allows 2 devices.');
                        }
                        Voice.say(v ? 'Pro tier unlocked.' : 'Free tier.');
                      },
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: <Widget>[
                  Expanded(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                      decoration: panelDeco(radius: 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text('TARGET SPEED', style: ts(8, color: Pal.dim, ls: 1)),
                          Row(
                            children: <Widget>[
                              InkWell(
                                onTap: () => setState(
                                    () => _targetSpeed = clampD(_targetSpeed - 1, 30, 152)),
                                child: const Icon(Icons.remove_circle_outline,
                                    size: 20, color: Pal.cyan),
                              ),
                              Expanded(
                                child: Center(
                                  child: Text('${_targetSpeed.round()}',
                                      style: ts(18, w: FontWeight.w900, ls: 0)),
                                ),
                              ),
                              InkWell(
                                onTap: () => setState(
                                    () => _targetSpeed = clampD(_targetSpeed + 1, 30, 152)),
                                child: const Icon(Icons.add_circle_outline,
                                    size: 20, color: Pal.cyan),
                              ),
                            ],
                          ),
                          Text('km/h', style: ts(8, color: Pal.dim)),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  _drawerStat('TOP SPEED',
                      _topSpeed == 0 ? '--' : _topSpeed.toStringAsFixed(1), 'km/h · session'),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: <Widget>[
                  _drawerStat('AVG COACH SCORE', avg, 'out of 100'),
                  const SizedBox(width: 8),
                  _drawerStat('DELIVERIES', '$_count', 'this session'),
                ],
              ),
              const SizedBox(height: 10),
              Text('RECENT DELIVERIES',
                  style: ts(10, color: Pal.cyan, w: FontWeight.w800, ls: 1.4)),
              const SizedBox(height: 4),
              if (_history.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: Center(
                    child: Text('No deliveries yet.\nBowl one to start the session.',
                        textAlign: TextAlign.center, style: ts(12, color: Pal.dim)),
                  ),
                )
              else
                ListView.separated(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: min(_history.length, 20),
                  separatorBuilder: (BuildContext c, int i) =>
                      Divider(height: 1, color: tint(Colors.white, 0.08)),
                  itemBuilder: (BuildContext c, int i) => _historyRow(_history[i]),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _drawerStat(String label, String value, String sub) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: panelDeco(radius: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(label, style: ts(8, color: Pal.dim, ls: 1)),
            const SizedBox(height: 2),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(value, style: ts(22, w: FontWeight.w900, ls: 0)),
            ),
            Text(sub, style: ts(8, color: Pal.dim)),
          ],
        ),
      ),
    );
  }

  Widget _historyRow(Delivery d) {
    Color oc = Pal.cyan;
    if (d.outcome == 'W') oc = Pal.red;
    if (d.outcome == '4') oc = Pal.green;
    if (d.outcome == '6') oc = Pal.purple;
    if (d.outcome == '0' || d.outcome == 'NETS') oc = Pal.dim;
    if (d.outcome == 'WD' || d.outcome == 'STUMPS') oc = Pal.amber;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: <Widget>[
          SizedBox(width: 34, child: Text('#${d.id}', style: ts(10, color: Pal.dim))),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text('${d.speed.toStringAsFixed(1)} km/h · ${d.length.label}',
                    style: ts(11.5, w: FontWeight.w700)),
                const SizedBox(height: 2),
                Text('${d.line.label} · swing ${d.swingLabel}',
                    style: ts(9.5, color: Pal.dim)),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(
              color: tint(oc, 0.2),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: tint(oc, 0.8)),
            ),
            child: Text(d.outcome, style: ts(10, color: oc, w: FontWeight.w800)),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 30,
            child: Text('${d.coach}',
                textAlign: TextAlign.right,
                style: ts(14, color: _scoreColor(d.coach), w: FontWeight.w900, ls: 0)),
          ),
        ],
      ),
    );
  }
}

// ============================================================================
//  DRS dialog (traffic lights + UltraEdge snicko)
// ============================================================================

class DrsDialog extends StatefulWidget {
  final Delivery delivery;
  final DrsResult result;
  final bool pro;
  final String info;
  const DrsDialog(
      {super.key,
      required this.delivery,
      required this.result,
      this.pro = false,
      this.info = ''});
  @override
  State<DrsDialog> createState() => _DrsDialogState();
}

class _DrsDialogState extends State<DrsDialog> with TickerProviderStateMixin {
  late final AnimationController _ctl;
  late final AnimationController _trace;
  TrajectoryPath? _path;
  bool _spoken = false;
  bool _traceStarted = false;

  @override
  void initState() {
    super.initState();
    _trace = AnimationController(vsync: this, duration: const Duration(milliseconds: 3600));
    if (widget.pro) _path = TrajectoryPath.build(widget.delivery);
    _ctl = AnimationController(
        vsync: this, duration: Duration(milliseconds: widget.pro ? 11000 : 4200))
      ..addListener(_tick)
      ..forward();
  }

  void _tick() {
    final double t = _ctl.value;
    if (widget.pro) {
      if (!_traceStarted && t >= 0.30) {
        _traceStarted = true;
        _trace.forward(from: 0);
      }
      if (!_spoken && t >= 0.72) {
        _spoken = true;
        Voice.say(widget.result.speech);
      }
    } else if (!_spoken && t >= 0.84) {
      _spoken = true;
      Voice.say(widget.result.speech);
    }
  }

  @override
  void dispose() {
    _ctl.dispose();
    _trace.dispose();
    super.dispose();
  }

  Color _lightColor(Light l) {
    switch (l) {
      case Light.green:
        return Pal.green;
      case Light.amber:
        return Pal.amber;
      case Light.red:
        return Pal.red;
    }
  }

  Widget _lamp(String title, Light light, String text, bool shown) {
    final Color col = shown ? _lightColor(light) : const Color(0xFF3A4757);
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: tint(Colors.white, 0.05),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: tint(col, 0.6)),
      ),
      child: Row(
        children: <Widget>[
          AnimatedContainer(
            duration: const Duration(milliseconds: 250),
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: col,
              boxShadow: shown
                  ? <BoxShadow>[BoxShadow(color: tint(col, 0.7), blurRadius: 16, spreadRadius: 2)]
                  : <BoxShadow>[],
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(title, style: ts(9, color: Pal.dim, ls: 1.2)),
                const SizedBox(height: 2),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(shown ? text : 'ANALYSING...',
                      style: ts(14, color: shown ? col : Pal.dim, w: FontWeight.w900)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return widget.pro ? _buildPro(context) : _buildFree(context);
  }

  // ------------------------------------------------------------ PRO (TV)

  Widget _stageChip(String label, bool active) {
    return Container(
      margin: const EdgeInsets.only(left: 4),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: active ? Pal.amber : tint(Colors.white, 0.06),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(label,
          style: ts(8.5, color: active ? Colors.black : Pal.dim, w: FontWeight.w900, ls: 0.8)),
    );
  }

  Widget _stage1(double t, Delivery d) {
    final double p = clampD(t / 0.27, 0, 1);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                  color: Pal.red, borderRadius: BorderRadius.circular(4)),
              child: Text('REPLAY', style: ts(8.5, w: FontWeight.w900, ls: 1)),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text('SLOW-MOTION 0.25x · ULTRAEDGE SNICKO',
                  style: ts(10, color: Pal.cyan, w: FontWeight.w800, ls: 1.1)),
            ),
            Text(p < 0.95 ? 'SCANNING...' : (d.hasEdge ? 'SPIKE DETECTED' : 'NO SPIKE'),
                style: ts(10,
                    color: p < 0.95 ? Pal.dim : (d.hasEdge ? Pal.amber : Pal.green),
                    w: FontWeight.w900,
                    ls: 1)),
          ],
        ),
        const SizedBox(height: 6),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: CustomPaint(
              painter: SnickoPainter(
                progress: p,
                hasEdge: d.hasEdge,
                spikeAt: d.edgeAt,
                seed: d.id * 7919 + 13,
              ),
              child: const SizedBox.expand(),
            ),
          ),
        ),
      ],
    );
  }

  Widget _stage2(DrsResult r, Delivery d) {
    final double tv = _trace.value;
    return Row(
      children: <Widget>[
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Stack(
              children: <Widget>[
                Positioned.fill(child: CustomPaint(painter: TurfPainter(), size: Size.infinite)),
                Positioned.fill(
                  child: CustomPaint(
                    painter: TracerPainter(
                      d: d,
                      path: _path,
                      view: ViewAngle.frontOn,
                      pitchM: d.pitchM,
                      anim: _trace,
                    ),
                    size: Size.infinite,
                  ),
                ),
                Positioned(
                  left: 8,
                  top: 6,
                  child: Text('3D BALL TRACKING · PITCH MAP',
                      style: ts(9.5, color: Pal.cyan, w: FontWeight.w900, ls: 1.2)),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: 200,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              _lamp('PITCHING', r.pitching, r.pitchingText, tv >= 0.62),
              _lamp('IMPACT', r.impact, r.impactText, tv >= 0.85),
              _lamp('WICKETS', r.wickets, r.wicketsText, tv >= 0.99),
            ],
          ),
        ),
      ],
    );
  }

  Widget _stage3(double t, DrsResult r) {
    final bool out = r.verdict.startsWith('OUT');
    final bool call = r.verdict.startsWith("UMPIRE");
    final String big = out ? 'OUT' : (call ? "UMPIRE'S CALL" : 'NOT OUT');
    final double flash = out ? (sin(t * 11.0 * 2 * pi * 3) + 1) / 2 : 0.0;
    return Row(
      children: <Widget>[
        SizedBox(
          width: 230,
          child: CustomPaint(
            painter: StumpsLedPainter(flash: flash, out: out, calm: call),
            size: Size.infinite,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Container(
            decoration: BoxDecoration(
              color: tint(r.verdictColor, 0.2 + 0.25 * flash),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: r.verdictColor, width: 2),
            ),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(big,
                        style: ts(56, color: r.verdictColor, w: FontWeight.w900, ls: 4)),
                  ),
                  const SizedBox(height: 6),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Text(r.verdict,
                        textAlign: TextAlign.center,
                        style: ts(12, color: Pal.ink, ls: 1)),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPro(BuildContext context) {
    final Size size = MediaQuery.of(context).size;
    final double w = min(size.width * 0.92, 820.0);
    final double h = min(size.height * 0.92, 360.0);
    final DrsResult r = widget.result;
    final Delivery d = widget.delivery;
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(8),
      child: Container(
        width: w,
        height: h,
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: <Color>[Color(0xFF0A1630), Color(0xFF050912)],
          ),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: tint(Pal.amber, 0.7), width: 1.4),
        ),
        child: AnimatedBuilder(
          animation: Listenable.merge(<Listenable>[_ctl, _trace]),
          builder: (BuildContext context, Widget? child) {
            final double t = _ctl.value;
            final int stage = t < 0.30 ? 1 : (t < 0.72 ? 2 : 3);
            Widget body;
            if (stage == 1) {
              body = _stage1(t, d);
            } else if (stage == 2) {
              body = _stage2(r, d);
            } else {
              body = _stage3(t, r);
            }
            return Column(
              children: <Widget>[
                Row(
                  children: <Widget>[
                    const Icon(Icons.tv, color: Pal.amber, size: 18),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text('DRS · TV REVIEW · BALL #${d.id}',
                          style: ts(12, color: Pal.amber, w: FontWeight.w900, ls: 1.4)),
                    ),
                    _stageChip('1 REPLAY', stage == 1),
                    _stageChip('2 TRACKING', stage == 2),
                    _stageChip('3 DECISION', stage == 3),
                    InkWell(
                      onTap: () => Navigator.of(context).pop(),
                      child: const Padding(
                        padding: EdgeInsets.all(4),
                        child: Icon(Icons.close, color: Pal.dim, size: 20),
                      ),
                    ),
                  ],
                ),
                if (widget.info.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(widget.info,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ts(9, color: Pal.dim, ls: 0.6)),
                  ),
                const SizedBox(height: 6),
                Expanded(child: body),
              ],
            );
          },
        ),
      ),
    );
  }

  // ----------------------------------------------------------------- FREE

  Widget _buildFree(BuildContext context) {
    final Size size = MediaQuery.of(context).size;
    final double w = min(size.width * 0.9, 780.0);
    final double h = min(size.height * 0.9, 350.0);
    final DrsResult r = widget.result;
    final Delivery d = widget.delivery;

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(8),
      child: Container(
        width: w,
        height: h,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: const Color(0xF2060D18),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: tint(Pal.cyan, 0.5), width: 1.2),
        ),
        child: AnimatedBuilder(
          animation: _ctl,
          builder: (BuildContext context, Widget? child) {
            final double t = _ctl.value;
            final bool done = t >= 0.84;
            return Column(
              children: <Widget>[
                Row(
                  children: <Widget>[
                    const Icon(Icons.gavel, color: Pal.amber, size: 18),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text('AI UMPIRE · DRS REVIEW · BALL #${d.id}',
                          style: ts(13, color: Pal.cyan, w: FontWeight.w900, ls: 1.4)),
                    ),
                    InkWell(
                      onTap: () => Navigator.of(context).pop(),
                      child: const Padding(
                        padding: EdgeInsets.all(4),
                        child: Icon(Icons.close, color: Pal.dim, size: 20),
                      ),
                    ),
                  ],
                ),
                if (widget.info.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(widget.info,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ts(9, color: Pal.dim, ls: 0.6)),
                  ),
                const SizedBox(height: 6),
                Expanded(
                  child: Row(
                    children: <Widget>[
                      SizedBox(
                        width: 250,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: <Widget>[
                            _lamp('PITCHING', r.pitching, r.pitchingText, t >= 0.18),
                            _lamp('IMPACT', r.impact, r.impactText, t >= 0.38),
                            _lamp('WICKETS', r.wickets, r.wicketsText, t >= 0.58),
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Row(
                              children: <Widget>[
                                Text('ULTRAEDGE · SNICKO AUDIO',
                                    style: ts(9.5, color: Pal.dim, ls: 1.2)),
                                const Spacer(),
                                Text(
                                    t < 0.8
                                        ? 'SCANNING...'
                                        : (d.hasEdge ? 'SPIKE DETECTED' : 'NO SPIKE'),
                                    style: ts(9.5,
                                        color: t < 0.8
                                            ? Pal.dim
                                            : (d.hasEdge ? Pal.amber : Pal.green),
                                        w: FontWeight.w800,
                                        ls: 1)),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Expanded(
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(10),
                                child: CustomPaint(
                                  painter: SnickoPainter(
                                    progress: clampD(t / 0.8, 0, 1),
                                    hasEdge: d.hasEdge,
                                    spikeAt: d.edgeAt,
                                    seed: d.id * 7919 + 13,
                                  ),
                                  child: const SizedBox.expand(),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                AnimatedContainer(
                  duration: const Duration(milliseconds: 300),
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
                  decoration: BoxDecoration(
                    color: done ? tint(r.verdictColor, 0.25) : tint(Colors.white, 0.06),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                        color: done ? r.verdictColor : tint(Colors.white, 0.2), width: 1.5),
                  ),
                  child: Center(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        done ? 'DECISION: ${r.verdict}' : 'CHECKING BALL-TRACKING DATA...',
                        style: ts(16,
                            color: done ? r.verdictColor : Pal.dim,
                            w: FontWeight.w900,
                            ls: 1.2),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

// ============================================================================
//  Analytics dialog: pitch heatmap, wagon wheel, speed history
// ============================================================================

class AnalyticsDialog extends StatelessWidget {
  final List<Delivery> history;
  final double pitchM;
  const AnalyticsDialog({super.key, required this.history, required this.pitchM});

  Widget _side(List<Widget> kids) {
    return SizedBox(
      width: 170,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: kids,
      ),
    );
  }

  Widget _row(String a, String b, Color c) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: <Widget>[
          Expanded(child: Text(a, style: ts(10, color: Pal.dim, ls: 0.8))),
          Text(b, style: ts(12, color: c, w: FontWeight.w900, ls: 0)),
        ],
      ),
    );
  }

  Widget _empty() => Center(
        child: Text('No deliveries yet - bowl a few balls first.',
            style: ts(12, color: Pal.dim)),
      );

  Widget _heat() {
    if (history.isEmpty) return _empty();
    final Map<PitchLength, int> cnt = <PitchLength, int>{};
    for (final Delivery d in history) {
      cnt[d.length] = (cnt[d.length] ?? 0) + 1;
    }
    final List<Widget> rows = <Widget>[];
    for (final PitchLength l in PitchLength.values) {
      final int c = cnt[l] ?? 0;
      rows.add(_row(l.label, '${(c * 100 / history.length).round()}%', Pal.amber));
    }
    return Row(
      children: <Widget>[
        Expanded(
          child: CustomPaint(
              painter: HeatPainter(history, pitchM), child: const SizedBox.expand()),
        ),
        const SizedBox(width: 10),
        _side(<Widget>[
          Text('PITCH MAP', style: ts(10, color: Pal.cyan, w: FontWeight.w900, ls: 1.4)),
          const SizedBox(height: 6),
          ...rows,
        ]),
      ],
    );
  }

  Widget _wagon() {
    final List<Delivery> shots =
        history.where((Delivery d) => d.shotAngle != null).toList();
    if (shots.isEmpty) return _empty();
    int n(int r) => shots.where((Delivery d) => d.runs == r).length;
    final int total = shots.fold<int>(0, (int a, Delivery d) => a + d.runs);
    return Row(
      children: <Widget>[
        Expanded(
          child: CustomPaint(
              painter: WagonPainter(shots), child: const SizedBox.expand()),
        ),
        const SizedBox(width: 10),
        _side(<Widget>[
          Text('WAGON WHEEL', style: ts(10, color: Pal.cyan, w: FontWeight.w900, ls: 1.4)),
          const SizedBox(height: 6),
          _row('SINGLES', '${n(1)}', const Color(0xFF4DA3FF)),
          _row('TWOS', '${n(2)}', Pal.cyan),
          _row('THREES', '${n(3)}', Pal.cyan),
          _row('FOURS', '${n(4)}', Pal.green),
          _row('SIXES', '${n(6)}', Pal.purple),
          _row('RUNS', '$total', Pal.amber),
        ]),
      ],
    );
  }

  Widget _graph() {
    if (history.isEmpty) return _empty();
    final List<double> sp = history.map((Delivery d) => d.speed).toList();
    final double avg = sp.fold<double>(0, (double a, double b) => a + b) / sp.length;
    final double top = sp.reduce(max);
    final double low = sp.reduce(min);
    final int coach =
        (history.fold<int>(0, (int a, Delivery d) => a + d.coach) / history.length).round();
    return Row(
      children: <Widget>[
        Expanded(
          child: CustomPaint(
              painter: SpeedGraphPainter(history), child: const SizedBox.expand()),
        ),
        const SizedBox(width: 10),
        _side(<Widget>[
          Text('SPEED HISTORY', style: ts(10, color: Pal.cyan, w: FontWeight.w900, ls: 1.4)),
          const SizedBox(height: 6),
          _row('BALLS', '${history.length}', Pal.ink),
          _row('TOP', '${top.toStringAsFixed(1)}', Pal.red),
          _row('AVERAGE', '${avg.toStringAsFixed(1)}', Pal.cyan),
          _row('LOWEST', '${low.toStringAsFixed(1)}', Pal.dim),
          _row('AVG COACH', '$coach', Pal.green),
        ]),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final Size size = MediaQuery.of(context).size;
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(8),
      child: Container(
        width: min(size.width * 0.92, 800.0),
        height: min(size.height * 0.9, 340.0),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: const Color(0xF2060D18),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: tint(Pal.cyan, 0.5), width: 1.2),
        ),
        child: DefaultTabController(
          length: 3,
          child: Column(
            children: <Widget>[
              Row(
                children: <Widget>[
                  const Icon(Icons.insights, color: Pal.amber, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text('BROADCAST ANALYTICS',
                        style: ts(13, color: Pal.cyan, w: FontWeight.w900, ls: 1.4)),
                  ),
                  InkWell(
                    onTap: () => Navigator.of(context).pop(),
                    child: const Padding(
                      padding: EdgeInsets.all(4),
                      child: Icon(Icons.close, color: Pal.dim, size: 20),
                    ),
                  ),
                ],
              ),
              TabBar(
                labelColor: Pal.cyan,
                unselectedLabelColor: Pal.dim,
                indicatorColor: Pal.cyan,
                labelStyle: ts(11, w: FontWeight.w800, ls: 1),
                tabs: const <Widget>[
                  Tab(text: 'PITCH HEATMAP'),
                  Tab(text: 'WAGON WHEEL'),
                  Tab(text: 'SPEED GRAPH'),
                ],
              ),
              const SizedBox(height: 8),
              Expanded(
                child: TabBarView(
                  children: <Widget>[_heat(), _wagon(), _graph()],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ============================================================================
//  Painters
// ============================================================================

class TurfPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final Rect r = Offset.zero & size;
    canvas.drawRect(
      r,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[Color(0xFF031109), Color(0xFF0A2A17)],
        ).createShader(r),
    );
    final Offset vp = Offset(size.width / 2, size.height * 0.28);
    final double step = size.width / 4.5;
    for (int i = -8; i < 8; i++) {
      final double x1 = size.width / 2 + i * step;
      final double x2 = x1 + step;
      final Path p = Path()
        ..moveTo(vp.dx, vp.dy)
        ..lineTo(x1, size.height)
        ..lineTo(x2, size.height)
        ..close();
      canvas.drawPath(
          p, Paint()..color = i.isEven ? const Color(0x1400E676) : const Color(0x0A000000));
    }
    final Paint grid = Paint()
      ..color = const Color(0x1200E5FF)
      ..strokeWidth = 1;
    for (int k = 1; k <= 16; k++) {
      final double u = k / 16.0;
      final double y = vp.dy + (size.height - vp.dy) * u * u;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    for (int i = -8; i <= 8; i++) {
      final double x = size.width / 2 + i * step;
      canvas.drawLine(vp, Offset(x, size.height), grid);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class CalibrationPainter extends CustomPainter {
  final double t;
  final double yards;
  CalibrationPainter(this.t, this.yards);

  @override
  void paint(Canvas canvas, Size size) {
    final double cx = size.width / 2;
    final Rect box = Rect.fromLTRB(
        size.width * MotionRadar.boxL,
        size.height * MotionRadar.boxT,
        size.width * MotionRadar.boxR,
        size.height * MotionRadar.boxB);
    canvas.drawRect(box, Paint()..color = tint(Pal.cyan, 0.05));

    final Paint dash = Paint()
      ..color = tint(Pal.cyan, 0.55)
      ..strokeWidth = 1.4
      ..style = PaintingStyle.stroke;
    final Paint bracket = Paint()
      ..color = Pal.cyan
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round;
    const double len = 20;
    void corner(Offset c, double dx, double dy) {
      canvas.drawLine(c, c.translate(dx * len, 0), bracket);
      canvas.drawLine(c, c.translate(0, dy * len), bracket);
    }

    corner(box.topLeft, 1, 1);
    corner(box.topRight, -1, 1);
    corner(box.bottomLeft, 1, -1);
    corner(box.bottomRight, -1, -1);

    double y = box.top;
    while (y < box.bottom) {
      canvas.drawLine(Offset(cx, y), Offset(cx, min(y + 8, box.bottom)), dash);
      y += 15;
    }
    final double sy = box.top + box.height * t;
    canvas.drawLine(Offset(box.left, sy), Offset(box.right, sy),
        Paint()
          ..color = tint(Pal.cyan, 0.35)
          ..strokeWidth = 1.6);

    drawText(canvas, 'PITCH CORRIDOR · ${yards.toStringAsFixed(1)} yd CALIBRATED',
        Offset(box.left + 2, box.top - 15),
        color: tint(Pal.cyan, 0.9), size: 9.5, letter: 1.2);
    drawText(canvas, 'STUMP LINE', Offset(cx, box.bottom + 4),
        color: tint(Pal.cyan, 0.9), size: 9.5, align: TextAlign.center, letter: 1.4);
  }

  @override
  bool shouldRepaint(covariant CalibrationPainter oldDelegate) =>
      oldDelegate.t != t || oldDelegate.yards != yards;
}

class SpeedoPainter extends CustomPainter {
  final double speed;
  SpeedoPainter(this.speed);

  @override
  void paint(Canvas canvas, Size size) {
    final Offset center = Offset(size.width / 2, size.height * 0.95);
    final double radius = min(size.width / 2 - 6, size.height * 0.9);
    final Rect rect = Rect.fromCircle(center: center, radius: radius);
    final double frac = clampD(speed / 160.0, 0, 1);

    canvas.drawArc(
      rect,
      pi,
      pi,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 7
        ..strokeCap = StrokeCap.round
        ..color = tint(Colors.white, 0.12),
    );
    if (frac > 0) {
      final Color c = Color.lerp(Pal.cyan, Pal.red, frac) ?? Pal.cyan;
      canvas.drawArc(
        rect,
        pi,
        pi * frac,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 7
          ..strokeCap = StrokeCap.round
          ..color = c,
      );
    }
    final Paint tick = Paint()
      ..color = tint(Colors.white, 0.45)
      ..strokeWidth = 1.2;
    for (int i = 0; i <= 12; i++) {
      final double a = pi + pi * i / 12.0;
      final double inner = radius - (i % 3 == 0 ? 14 : 10);
      canvas.drawLine(
        Offset(center.dx + cos(a) * inner, center.dy + sin(a) * inner),
        Offset(center.dx + cos(a) * (radius - 6), center.dy + sin(a) * (radius - 6)),
        tick,
      );
    }
    final double na = pi + pi * frac;
    canvas.drawLine(
      center,
      Offset(center.dx + cos(na) * (radius - 18), center.dy + sin(na) * (radius - 18)),
      Paint()
        ..color = Pal.amber
        ..strokeWidth = 2.2
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawCircle(center, 4, Paint()..color = Pal.amber);
  }

  @override
  bool shouldRepaint(covariant SpeedoPainter oldDelegate) => oldDelegate.speed != speed;
}

class SnickoPainter extends CustomPainter {
  final double progress;
  final bool hasEdge;
  final double spikeAt;
  final int seed;
  SnickoPainter({
    required this.progress,
    required this.hasEdge,
    required this.spikeAt,
    required this.seed,
  });

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xFF05101A));
    final Paint grid = Paint()
      ..color = tint(Pal.cyan, 0.12)
      ..strokeWidth = 1;
    for (int i = 1; i < 8; i++) {
      final double x = size.width * i / 8;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), grid);
    }
    for (int j = 1; j < 4; j++) {
      final double y = size.height * j / 4;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    final double mid = size.height * 0.5;
    canvas.drawLine(
        Offset(0, mid), Offset(size.width, mid), Paint()..color = tint(Pal.cyan, 0.25));

    final Random rnd = Random(seed);
    const int n = 420;
    final int upto = (n * progress).round();
    final Path path = Path();
    for (int i = 0; i <= upto && i <= n; i++) {
      final double x = i / n;
      double a = (rnd.nextDouble() - 0.5) * 0.10 + sin(x * 90) * 0.03;
      final double dx = (x - spikeAt) * (hasEdge ? 38 : 60);
      final double bump = exp(-dx * dx);
      if (hasEdge) {
        a += bump * (rnd.nextDouble() * 0.5 + 0.5) * 0.9 * (i.isEven ? 1 : -1);
      } else {
        a += bump * 0.05 * (i.isEven ? 1 : -1);
      }
      final double px = x * size.width;
      final double py = mid - a * size.height * 0.45;
      if (i == 0) {
        path.moveTo(px, py);
      } else {
        path.lineTo(px, py);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4
        ..color = tint(Pal.green, 0.35)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
    );
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..color = Pal.green,
    );

    if (progress >= spikeAt) {
      final double sx = spikeAt * size.width;
      final Color c = hasEdge ? Pal.amber : tint(Pal.dim, 0.9);
      double y = 0;
      while (y < size.height) {
        canvas.drawLine(
            Offset(sx, y),
            Offset(sx, min(y + 6, size.height)),
            Paint()
              ..color = c
              ..strokeWidth = 1.2);
        y += 11;
      }
      drawText(canvas, hasEdge ? 'BAT-BALL CONTACT' : 'NO CONTACT',
          Offset(min(sx + 6, size.width - 110), 6),
          color: c, size: 9.5, letter: 1);
    }
    final double cursorX = progress * size.width;
    canvas.drawLine(
      Offset(cursorX, 0),
      Offset(cursorX, size.height),
      Paint()
        ..color = tint(Pal.cyan, 0.5)
        ..strokeWidth = 1.2,
    );
  }

  @override
  bool shouldRepaint(covariant SnickoPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.hasEdge != hasEdge ||
      oldDelegate.seed != seed;
}

class TracerPainter extends CustomPainter {
  final Delivery? d;
  final TrajectoryPath? path;
  final ViewAngle view;
  final double pitchM;
  final Animation<double> anim;

  TracerPainter({
    required this.d,
    required this.path,
    required this.view,
    required this.pitchM,
    required this.anim,
  }) : super(repaint: anim);

  void _line3(Canvas canvas, Size size, CameraRig rig, Vec3 a, Vec3 b, Paint p) {
    final Projected? pa = rig.project(a, size);
    final Projected? pb = rig.project(b, size);
    if (pa != null && pb != null) canvas.drawLine(pa.o, pb.o, p);
  }

  void _drawPitch(Canvas canvas, Size size, CameraRig rig) {
    const double hw = 1.525;
    final double len = pitchM;
    final List<Vec3> corners = <Vec3>[
      const Vec3(-hw, 0, -0.3),
      const Vec3(hw, 0, -0.3),
      Vec3(hw, 0, len + 0.3),
      Vec3(-hw, 0, len + 0.3),
    ];
    final List<Projected?> pr = corners.map((Vec3 c) => rig.project(c, size)).toList();
    final Paint edge = Paint()
      ..color = tint(Colors.white, 0.35)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;
    if (pr.every((Projected? e) => e != null)) {
      final Path poly = Path()..moveTo(pr[0]!.o.dx, pr[0]!.o.dy);
      for (int i = 1; i < pr.length; i++) {
        poly.lineTo(pr[i]!.o.dx, pr[i]!.o.dy);
      }
      poly.close();
      canvas.drawPath(poly, Paint()..color = const Color(0x29D7B98A));
      canvas.drawPath(poly, edge);
    } else {
      _line3(canvas, size, rig, corners[0], corners[3], edge);
      _line3(canvas, size, rig, corners[1], corners[2], edge);
    }

    final Paint crease = Paint()
      ..color = tint(Colors.white, 0.55)
      ..strokeWidth = 1.2;
    for (final double z in <double>[0, 1.22, len - 1.22, len]) {
      _line3(canvas, size, rig, Vec3(-1.32, 0, z), Vec3(1.32, 0, z), crease);
    }

    for (final double z in <double>[0, len]) {
      final bool near = z == 0;
      for (final double sx in <double>[-0.1143, 0, 0.1143]) {
        final Projected? base = rig.project(Vec3(sx, 0, z), size);
        final Projected? top = rig.project(Vec3(sx, 0.711, z), size);
        if (base != null && top != null) {
          final double w = clampD(base.s * 0.03, 1.6, 5.5);
          canvas.drawLine(
            base.o,
            top.o,
            Paint()
              ..color = near ? const Color(0xFFFFE9B0) : tint(Colors.white, 0.6)
              ..strokeWidth = w
              ..strokeCap = StrokeCap.round,
          );
        }
      }
      _line3(
        canvas,
        size,
        rig,
        Vec3(-0.1143, 0.711, z),
        Vec3(0.1143, 0.711, z),
        Paint()
          ..color = near ? Pal.amber : tint(Colors.white, 0.6)
          ..strokeWidth = 2,
      );
    }
  }

  Path _buildPath(CameraRig rig, Size size, List<Vec3> v) {
    final Path p = Path();
    bool pen = false;
    for (final Vec3 w in v) {
      final Projected? pr = rig.project(w, size);
      if (pr == null) {
        pen = false;
        continue;
      }
      if (!pen) {
        p.moveTo(pr.o.dx, pr.o.dy);
        pen = true;
      } else {
        p.lineTo(pr.o.dx, pr.o.dy);
      }
    }
    return p;
  }

  void _glowStroke(Canvas canvas, Path p, Color col, double w) {
    canvas.drawPath(
      p,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = w * 4.2
        ..color = tint(col, 0.45)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, w * 2.2),
    );
    canvas.drawPath(
      p,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = w * 1.9
        ..color = col,
    );
    canvas.drawPath(
      p,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = w * 0.8
        ..color = tint(Colors.white, 0.95),
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    final CameraRig rig = CameraRig.forView(view, pitchM);
    _drawPitch(canvas, size, rig);

    final Delivery? dl = d;
    final TrajectoryPath? tp = path;
    if (dl == null || tp == null) return;

    final List<Vec3> pts = tp.pts;
    final int last = pts.length - 1;
    final double f = clampD(anim.value, 0, 1) * last;
    final int whole = clampI(f.floor(), 0, last);
    final double frac = f - whole;
    final List<Vec3> vis = pts.sublist(0, whole + 1);
    Vec3 head = pts[whole];
    if (whole < last) {
      final Vec3 a = pts[whole];
      final Vec3 b = pts[whole + 1];
      head = Vec3(a.x + (b.x - a.x) * frac, a.y + (b.y - a.y) * frac,
          a.z + (b.z - a.z) * frac);
      vis.add(head);
    }

    final double w = size.height / 110.0;
    final int bi = tp.bounceIndex;

    final List<Vec3> shadowPts = vis.map((Vec3 v) => Vec3(v.x, 0, v.z)).toList();
    canvas.drawPath(
      _buildPath(rig, size, shadowPts),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = w * 1.1
        ..strokeCap = StrokeCap.round
        ..color = const Color(0x55000000),
    );

    final List<Vec3> preSeg = vis.length > bi + 1 ? vis.sublist(0, bi + 1) : vis;
    final List<Vec3> postSeg = vis.length > bi ? vis.sublist(bi) : <Vec3>[];
    _glowStroke(canvas, _buildPath(rig, size, preSeg), Pal.cyan, w);
    if (postSeg.length > 1) {
      _glowStroke(canvas, _buildPath(rig, size, postSeg), Pal.amber, w);
    }

    final Projected? rel = rig.project(pts.first, size);
    if (rel != null) {
      canvas.drawCircle(
        rel.o,
        clampD(rel.s * 0.12, 4, 10),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = tint(Pal.cyan, 0.8),
      );
      drawText(canvas, 'RELEASE', rel.o.translate(0, -22),
          color: tint(Pal.cyan, 0.95), size: 9, align: TextAlign.center, letter: 1);
    }

    if (f >= bi) {
      final Projected? bp = rig.project(pts[bi], size);
      if (bp != null) {
        final double r = clampD(bp.s * 0.14, 5, 15);
        canvas.drawCircle(
          bp.o,
          r * 2.2,
          Paint()
            ..color = tint(Pal.red, 0.35)
            ..maskFilter = MaskFilter.blur(BlurStyle.normal, r),
        );
        canvas.drawCircle(bp.o, r, Paint()..color = Pal.red);
        canvas.drawCircle(
          bp.o,
          r,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..color = Colors.white,
        );
        canvas.drawCircle(
          bp.o,
          r * 1.9,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2
            ..color = tint(Pal.red, 0.7),
        );
        drawText(canvas, 'BOUNCE ${dl.bounceZ.toStringAsFixed(1)} m', bp.o.translate(0, r + 6),
            color: Colors.white, size: 9.5, align: TextAlign.center);
      }
    }

    final Projected? hp = rig.project(head, size);
    if (hp != null) {
      final double r = clampD(hp.s * 0.11, 4.5, 13);
      final Color hc = f >= bi ? Pal.amber : Pal.cyan;
      canvas.drawCircle(
        hp.o,
        r * 2.4,
        Paint()
          ..color = tint(hc, 0.4)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, r),
      );
      canvas.drawCircle(hp.o, r, Paint()..color = Colors.white);
      canvas.drawCircle(hp.o, r * 0.45, Paint()..color = tint(Pal.red, 0.9));
    }

    if (anim.value >= 0.985) {
      final Projected? ip = rig.project(pts[last], size);
      if (ip != null) {
        final double r = clampD(ip.s * 0.2, 10, 22);
        if (dl.hitsStumps) {
          canvas.drawCircle(
            ip.o,
            r * 1.6,
            Paint()
              ..color = tint(Pal.red, 0.4)
              ..maskFilter = MaskFilter.blur(BlurStyle.normal, r * 0.8),
          );
          for (int k = 0; k < 3; k++) {
            canvas.drawCircle(
              ip.o,
              r * (0.5 + k * 0.4),
              Paint()
                ..style = PaintingStyle.stroke
                ..strokeWidth = 2
                ..color = k == 0 ? Colors.white : Pal.red,
            );
          }
          drawText(canvas, 'STUMPS HIT', ip.o.translate(0, -r - 16),
              color: Pal.red, size: 11, align: TextAlign.center, letter: 1.2);
        } else {
          canvas.drawCircle(
            ip.o,
            r,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.6
              ..color = tint(Pal.cyan, 0.8),
          );
          drawText(canvas, dl.finalY > 0.711 ? 'PASSING OVER' : 'MISSING',
              ip.o.translate(0, -r - 16),
              color: Pal.cyan, size: 10, align: TextAlign.center, letter: 1.2);
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant TracerPainter oldDelegate) =>
      oldDelegate.d != d ||
      oldDelegate.path != path ||
      oldDelegate.view != view ||
      oldDelegate.pitchM != pitchM;
}

class HeatPainter extends CustomPainter {
  final List<Delivery> data;
  final double pitchM;
  HeatPainter(this.data, this.pitchM);

  @override
  void paint(Canvas canvas, Size size) {
    final double k = pitchM / 20.12;
    const double zMax = 12.0;
    const double hw = 1.2;
    final Rect r = Rect.fromLTWH(6, 18, size.width - 12, size.height - 28);
    canvas.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(10)),
        Paint()..color = const Color(0xFF2B2417));

    double xOf(double z) => r.left + r.width * clampD(z / zMax, 0, 1);
    double yOf(double x) => r.center.dy - clampD(x / hw, -1, 1) * r.height / 2;

    final List<double> edges = <double>[0, 2 * k, 4 * k, 6 * k, 8 * k, zMax];
    const List<String> names = <String>['YORKER', 'FULL', 'GOOD', 'SHORT', 'BOUNCER'];
    for (int i = 0; i < 5; i++) {
      final double x0 = xOf(edges[i]);
      final double x1 = xOf(edges[i + 1]);
      if (x1 <= x0) continue;
      canvas.drawRect(
        Rect.fromLTRB(x0, r.top, x1, r.bottom),
        Paint()..color = i.isEven ? const Color(0x14FFFFFF) : const Color(0x08FFFFFF),
      );
      canvas.drawLine(Offset(x0, r.top), Offset(x0, r.bottom),
          Paint()..color = const Color(0x33FFFFFF));
      drawText(canvas, names[i], Offset((x0 + x1) / 2, r.top - 14),
          color: Pal.dim, size: 8.5, align: TextAlign.center, letter: 0.8);
    }
    final Paint stump = Paint()
      ..color = const Color(0x55FFB300)
      ..strokeWidth = 1;
    canvas.drawLine(Offset(r.left, yOf(0.1143)), Offset(r.right, yOf(0.1143)), stump);
    canvas.drawLine(Offset(r.left, yOf(-0.1143)), Offset(r.right, yOf(-0.1143)), stump);
    canvas.drawRect(Rect.fromLTRB(r.left, yOf(0.1143), r.left + 4, yOf(-0.1143)),
        Paint()..color = Pal.amber);

    for (final Delivery d in data) {
      final Offset c = Offset(xOf(d.bounceZ), yOf(d.bounceX));
      canvas.drawCircle(
        c,
        r.height * 0.1,
        Paint()
          ..color = tint(Pal.red, 0.22)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, r.height * 0.07),
      );
    }
    for (final Delivery d in data) {
      canvas.drawCircle(Offset(xOf(d.bounceZ), yOf(d.bounceX)), 2.4,
          Paint()..color = tint(Pal.amber, 0.95));
    }
    drawText(canvas, 'BATTER END', Offset(r.left + 8, r.bottom - 13),
        color: Pal.dim, size: 8, letter: 1);
  }

  @override
  bool shouldRepaint(covariant HeatPainter oldDelegate) => true;
}

class WagonPainter extends CustomPainter {
  final List<Delivery> shots;
  WagonPainter(this.shots);

  @override
  void paint(Canvas canvas, Size size) {
    final Offset c = size.center(Offset.zero);
    final double rad = min(size.width, size.height) / 2 - 6;
    canvas.drawCircle(c, rad, Paint()..color = const Color(0xFF0E3B22));
    canvas.drawCircle(
        c,
        rad,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = tint(Colors.white, 0.6));
    canvas.drawCircle(
        c,
        rad * 0.5,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = tint(Colors.white, 0.3));
    for (int i = 0; i < 8; i++) {
      final double a = i * pi / 4 + pi / 8;
      canvas.drawLine(c, Offset(c.dx + cos(a) * rad, c.dy + sin(a) * rad),
          Paint()..color = tint(Colors.white, 0.08));
    }
    canvas.drawRect(Rect.fromCenter(center: c, width: rad * 0.07, height: rad * 0.3),
        Paint()..color = const Color(0xFFC9AE7C));

    for (final Delivery d in shots) {
      final double a = d.shotAngle ?? 0;
      final double base = switch (d.runs) {
        6 => 1.0,
        4 => 0.96,
        3 => 0.78,
        2 => 0.62,
        _ => 0.4,
      };
      final double frac = clampD(base - ((d.id * 37) % 10) / 100.0, 0.2, 1.0);
      final Color col = switch (d.runs) {
        6 => Pal.purple,
        4 => Pal.green,
        3 || 2 => Pal.cyan,
        _ => const Color(0xFF4DA3FF),
      };
      final Offset e = Offset(c.dx + cos(a) * rad * frac, c.dy + sin(a) * rad * frac);
      canvas.drawLine(
          c,
          e,
          Paint()
            ..color = tint(col, 0.9)
            ..strokeWidth = d.runs >= 4 ? 2.4 : 1.6
            ..strokeCap = StrokeCap.round);
      canvas.drawCircle(e, 3.2, Paint()..color = col);
    }
  }

  @override
  bool shouldRepaint(covariant WagonPainter oldDelegate) => true;
}

class SpeedGraphPainter extends CustomPainter {
  final List<Delivery> history;
  SpeedGraphPainter(this.history);

  @override
  void paint(Canvas canvas, Size size) {
    final List<double> sp = history.take(24).toList().reversed.map((Delivery d) => d.speed).toList();
    if (sp.isEmpty) return;
    final Rect r = Rect.fromLTWH(34, 10, size.width - 44, size.height - 28);
    double lo = sp.reduce(min) - 5;
    double hi = sp.reduce(max) + 5;
    if (hi - lo < 10) {
      lo -= 5;
      hi += 5;
    }
    final Paint grid = Paint()
      ..color = tint(Pal.cyan, 0.14)
      ..strokeWidth = 1;
    for (int i = 0; i <= 4; i++) {
      final double y = r.top + r.height * i / 4;
      canvas.drawLine(Offset(r.left, y), Offset(r.right, y), grid);
      final double v = hi - (hi - lo) * i / 4;
      drawText(canvas, v.round().toString(), Offset(r.left - 6, y - 6),
          color: Pal.dim, size: 9, align: TextAlign.right, letter: 0);
    }
    double xOf(int i) => sp.length == 1 ? r.center.dx : r.left + r.width * i / (sp.length - 1);
    double yOf(double v) => r.bottom - r.height * (v - lo) / (hi - lo);

    final Path line = Path();
    for (int i = 0; i < sp.length; i++) {
      final Offset p = Offset(xOf(i), yOf(sp[i]));
      if (i == 0) {
        line.moveTo(p.dx, p.dy);
      } else {
        line.lineTo(p.dx, p.dy);
      }
    }
    final Path fill = Path.from(line)
      ..lineTo(xOf(sp.length - 1), r.bottom)
      ..lineTo(xOf(0), r.bottom)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[tint(Pal.cyan, 0.35), tint(Pal.cyan, 0.0)],
        ).createShader(r),
    );
    canvas.drawPath(
      line,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..strokeJoin = StrokeJoin.round
        ..color = Pal.cyan,
    );

    final double avg = sp.fold<double>(0, (double a, double b) => a + b) / sp.length;
    final double ay = yOf(avg);
    double x = r.left;
    while (x < r.right) {
      canvas.drawLine(Offset(x, ay), Offset(min(x + 6, r.right), ay),
          Paint()
            ..color = Pal.amber
            ..strokeWidth = 1.2);
      x += 11;
    }
    drawText(canvas, 'AVG ${avg.toStringAsFixed(1)}', Offset(r.right - 4, ay - 13),
        color: Pal.amber, size: 9, align: TextAlign.right);

    final double top = sp.reduce(max);
    for (int i = 0; i < sp.length; i++) {
      final bool isTop = sp[i] == top;
      canvas.drawCircle(Offset(xOf(i), yOf(sp[i])), isTop ? 5 : 3,
          Paint()..color = isTop ? Pal.red : Pal.cyan);
      if (isTop) {
        drawText(canvas, top.toStringAsFixed(1), Offset(xOf(i), yOf(sp[i]) - 16),
            color: Pal.red, size: 9.5, align: TextAlign.center);
      }
    }
    drawText(canvas, 'OLDEST', Offset(r.left, r.bottom + 4),
        color: Pal.dim, size: 8.5, letter: 1);
    drawText(canvas, 'LATEST', Offset(r.right, r.bottom + 4),
        color: Pal.dim, size: 8.5, align: TextAlign.right, letter: 1);
  }

  @override
  bool shouldRepaint(covariant SpeedGraphPainter oldDelegate) => true;
}

// ============================================================================
//  Splash / intro (video asset with animated fallback)
// ============================================================================

class SplashIntroScreen extends StatefulWidget {
  final VoidCallback onDone;
  const SplashIntroScreen({super.key, required this.onDone});
  @override
  State<SplashIntroScreen> createState() => _SplashIntroScreenState();
}

class _SplashIntroScreenState extends State<SplashIntroScreen>
    with SingleTickerProviderStateMixin {
  static const int introMs = 3500;
  late final AnimationController _ctl;
  VideoPlayerController? _vid;
  Timer? _safety;
  bool _videoMode = false;
  bool _done = false;

  @override
  void initState() {
    super.initState();
    _ctl = AnimationController(vsync: this, duration: const Duration(milliseconds: introMs))
      ..addStatusListener((AnimationStatus s) {
        if (s == AnimationStatus.completed && !_videoMode) _finish();
      })
      ..forward();
    _tryVideo();
  }

  Future<void> _tryVideo() async {
    final VideoPlayerController c = VideoPlayerController.asset('assets/intro.mp4');
    try {
      await c.initialize().timeout(const Duration(milliseconds: 1500));
      if (!mounted || _done) {
        await c.dispose();
        return;
      }
      await c.setLooping(false);
      c.addListener(_vidTick);
      await c.play();
      _safety = Timer(const Duration(seconds: 12), _finish);
      setState(() {
        _vid = c;
        _videoMode = true;
      });
    } catch (_) {
      try {
        await c.dispose();
      } catch (_) {}
    }
  }

  void _vidTick() {
    final VideoPlayerController? c = _vid;
    if (c == null) return;
    final v = c.value;
    if (v.isInitialized &&
        v.duration > Duration.zero &&
        v.position >= v.duration - const Duration(milliseconds: 120)) {
      _finish();
    }
  }

  void _finish() {
    if (_done) return;
    _done = true;
    widget.onDone();
  }

  @override
  void dispose() {
    _safety?.cancel();
    _ctl.dispose();
    _vid?.removeListener(_vidTick);
    _vid?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final VideoPlayerController? v = _vid;
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          AnimatedBuilder(
            animation: _ctl,
            builder: (BuildContext context, Widget? child) {
              final double t = _ctl.value;
              final double logo = clampD((t - 0.45) / 0.3, 0, 1);
              double prog = t;
              if (_videoMode && v != null && v.value.duration > Duration.zero) {
                prog = clampD(v.value.position.inMilliseconds / v.value.duration.inMilliseconds,
                    0, 1);
              }
              return Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  CustomPaint(painter: IntroPainter(t), size: Size.infinite),
                  Align(
                    alignment: const Alignment(0, -0.1),
                    child: Opacity(
                      opacity: logo,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          const Icon(Icons.sports_cricket, size: 54, color: Pal.cyan),
                          const SizedBox(height: 6),
                          Text('CRICPRISM',
                              style: ts(40, w: FontWeight.w900, ls: 6 + (1 - logo) * 14)),
                          const SizedBox(height: 6),
                          Text('LIVE BROADCAST · SPEED RADAR · AI DRS',
                              style: ts(10, color: Pal.cyan, w: FontWeight.w800, ls: 2)),
                        ],
                      ),
                    ),
                  ),
                  Positioned(
                    left: 60,
                    right: 60,
                    bottom: 28,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            Text('LOADING', style: ts(9, color: Pal.dim, ls: 2)),
                            const Spacer(),
                            Text('${(prog * 100).round()}%',
                                style: ts(11, color: Pal.cyan, w: FontWeight.w900)),
                          ],
                        ),
                        const SizedBox(height: 4),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: LinearProgressIndicator(
                            value: prog,
                            minHeight: 6,
                            color: Pal.cyan,
                            backgroundColor: tint(Colors.white, 0.1),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
          if (_videoMode && v != null && v.value.isInitialized)
            SizedBox.expand(
              child: FittedBox(
                fit: BoxFit.cover,
                child: SizedBox(
                  width: v.value.size.width,
                  height: v.value.size.height,
                  child: VideoPlayer(v),
                ),
              ),
            ),
          SafeArea(
            child: Align(
              alignment: Alignment.topRight,
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: GestureDetector(
                  onTap: _finish,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: panelDeco(radius: 16),
                    child: Text('SKIP >>',
                        style: ts(11, color: Pal.ink, w: FontWeight.w900, ls: 1.2)),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class IntroPainter extends CustomPainter {
  final double t;
  IntroPainter(this.t);

  @override
  void paint(Canvas canvas, Size size) {
    final Rect r = Offset.zero & size;
    canvas.drawRect(
      r,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[Color(0xFF02050C), Color(0xFF06223A), Color(0xFF031109)],
        ).createShader(r),
    );
    // Stadium floodlight beams
    final double beam = clampD(t / 0.35, 0, 1);
    for (int i = 0; i < 5; i++) {
      final double x = size.width * (0.1 + i * 0.2);
      final double sway = sin(t * 3 + i) * 18;
      final Path p = Path()
        ..moveTo(x, 0)
        ..lineTo(x - 60 + sway, size.height * 0.85)
        ..lineTo(x + 60 + sway, size.height * 0.85)
        ..close();
      canvas.drawPath(p, Paint()..color = tint(Pal.cyan, 0.07 * beam));
    }
    // Pitch ellipse
    final Offset c = Offset(size.width / 2, size.height * 0.78);
    canvas.drawOval(
      Rect.fromCenter(center: c, width: size.width * 0.8, height: size.height * 0.22),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = tint(Pal.green, 0.35 * beam),
    );
    // Laser ball on a curved path (quadratic bezier)
    final double bt = clampD((t - 0.05) / 0.6, 0, 1);
    final Offset a = Offset(size.width * 0.05, size.height * 0.2);
    final Offset b = Offset(size.width * 0.45, size.height * 0.95);
    final Offset e = Offset(size.width * 0.95, size.height * 0.35);
    Offset at(double u) {
      final double v = 1 - u;
      return Offset(
        v * v * a.dx + 2 * v * u * b.dx + u * u * e.dx,
        v * v * a.dy + 2 * v * u * b.dy + u * u * e.dy,
      );
    }

    if (bt > 0) {
      final Path trail = Path()..moveTo(a.dx, a.dy);
      const int n = 40;
      for (int i = 1; i <= n; i++) {
        final double u = bt * i / n;
        final Offset q = at(u);
        trail.lineTo(q.dx, q.dy);
      }
      canvas.drawPath(
        trail,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 8
          ..strokeCap = StrokeCap.round
          ..color = tint(Pal.cyan, 0.4)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8),
      );
      canvas.drawPath(
        trail,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.4
          ..strokeCap = StrokeCap.round
          ..color = bt < 0.5 ? Pal.cyan : Pal.amber,
      );
      final Offset head = at(bt);
      canvas.drawCircle(head, 12, Paint()..color = tint(Pal.amber, 0.5));
      canvas.drawCircle(head, 5, Paint()..color = Colors.white);
    }
    // Bounce ring
    if (bt >= 0.5) {
      final double rr = clampD((bt - 0.5) / 0.5, 0, 1);
      final Offset bp = at(0.5);
      canvas.drawCircle(
        bp,
        8 + rr * 40,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = tint(Pal.red, 0.8 * (1 - rr)),
      );
    }
    // Flash when the logo lands
    final double fl = 1 - clampD((t - 0.62).abs() / 0.08, 0, 1);
    if (fl > 0) canvas.drawRect(r, Paint()..color = tint(Colors.white, 0.18 * fl));
  }

  @override
  bool shouldRepaint(covariant IntroPainter oldDelegate) => oldDelegate.t != t;
}

// ============================================================================
//  Flashing LED stumps (Pro TV DRS, stage 3)
// ============================================================================

class StumpsLedPainter extends CustomPainter {
  final double flash;
  final bool out;
  final bool calm;
  StumpsLedPainter({required this.flash, required this.out, required this.calm});

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    final double h = size.height;
    final double sw = w * 0.07;
    final double gap = w * 0.16;
    final double top = h * 0.16;
    final double bottom = h * 0.9;
    final Color led = out ? Pal.red : (calm ? Pal.amber : tint(Colors.white, 0.35));
    final double glow = out ? 0.25 + 0.75 * flash : (calm ? 0.55 : 0.12);
    final double cx = w / 2;
    for (int i = -1; i <= 1; i++) {
      final double x = cx + i * gap;
      final RRect stump = RRect.fromRectAndRadius(
        Rect.fromLTRB(x - sw / 2, top, x + sw / 2, bottom),
        Radius.circular(sw / 2),
      );
      canvas.drawRRect(stump, Paint()..color = const Color(0xFFE8D9B0));
      canvas.drawRRect(
        stump,
        Paint()
          ..color = tint(led, glow)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10),
      );
      canvas.drawRect(
        Rect.fromLTRB(x - 1.5, top + 4, x + 1.5, bottom - 4),
        Paint()..color = tint(led, glow.clamp(0.2, 1.0).toDouble()),
      );
    }
    for (int i = 0; i < 2; i++) {
      final double x0 = cx + (i - 1) * gap + sw / 2;
      final double x1 = x0 + gap - sw;
      final Rect bail = Rect.fromLTRB(x0, top - 6, x1, top - 1);
      canvas.drawRect(
        bail,
        Paint()
          ..color = tint(led, glow)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
      );
      canvas.drawRect(bail, Paint()..color = tint(led, glow.clamp(0.3, 1.0).toDouble()));
    }
    canvas.drawLine(Offset(w * 0.1, bottom), Offset(w * 0.9, bottom),
        Paint()
          ..color = tint(Colors.white, 0.3)
          ..strokeWidth = 2);
  }

  @override
  bool shouldRepaint(covariant StumpsLedPainter oldDelegate) =>
      oldDelegate.flash != flash || oldDelegate.out != out || oldDelegate.calm != calm;
}

// ============================================================================
//  Multi-cam sync sheet (Host / Join CAM 1..10)
// ============================================================================

class _MultiCamSheet extends StatefulWidget {
  final MultiCamSync sync;
  final bool isPro;
  final String defaultName;
  final ViewAngle view;
  final ValueChanged<SyncEventType> onAction;
  final void Function(ViewAngle v, bool allPhones) onView;
  const _MultiCamSheet({
    required this.sync,
    required this.isPro,
    required this.defaultName,
    required this.view,
    required this.onAction,
    required this.onView,
  });
  @override
  State<_MultiCamSheet> createState() => _MultiCamSheetState();
}

class _MultiCamSheetState extends State<_MultiCamSheet> {
  late final TextEditingController _name = TextEditingController(text: widget.defaultName);
  final TextEditingController _ip =
      TextEditingController(text: MultiCamSync.defaultHotspotIp);
  late ViewAngle _view = widget.view;
  bool _host = true;
  bool _allPhones = false;
  int _pref = 0;
  List<String> _addrs = <String>[];
  bool _busy = false;
  String _err = '';

  int get _limit => widget.isPro ? MultiCamSync.maxDevices : 2;

  @override
  void initState() {
    super.initState();
    if (widget.sync.role == SyncRole.join) _host = false;
    _addrs = widget.sync.hostAddresses;
  }

  @override
  void dispose() {
    _name.dispose();
    _ip.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    setState(() {
      _busy = true;
      _err = '';
    });
    try {
      if (_host) {
        await widget.sync.startHost(name: _name.text, limit: _limit);
        _addrs = widget.sync.hostAddresses;
      } else {
        final String? h = MultiCamSync.parseHost(_ip.text);
        if (h == null) {
          _err = 'Enter the host IP like 192.168.43.1 (shown on the host phone).';
        } else {
          final String? hint = await MultiCamSync.subnetHint(h);
          if (hint != null) _err = hint;
          await widget.sync.join(h, name: _name.text, preferredCam: _pref == 0 ? null : _pref);
        }
      }
    } catch (e) {
      _err = 'Could not start: $e';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _stop({bool close = false}) async {
    await widget.sync.stop();
    if (!mounted) return;
    setState(() {
      _addrs = <String>[];
      _err = '';
    });
    if (close) Navigator.of(context).pop();
  }

  Widget _roleChip(String label, bool sel, VoidCallback onTap) {
    return Expanded(
      child: GestureDetector(
        onTap: widget.sync.role != null ? null : onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: sel ? Pal.cyan : Colors.transparent,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: tint(Pal.cyan, 0.5)),
          ),
          child: Center(
            child: Text(label,
                style: ts(11, color: sel ? Colors.black : Pal.ink, w: FontWeight.w900, ls: 1)),
          ),
        ),
      ),
    );
  }

  Widget _trigBtn(String label, Color c, SyncEventType t, bool enabled) {
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: OutlinedButton(
          onPressed: enabled ? () => widget.onAction(t) : null,
          style: OutlinedButton.styleFrom(side: BorderSide(color: tint(c, 0.8))),
          child: Text(label, style: ts(11, color: c, w: FontWeight.w900, ls: 0.8)),
        ),
      ),
    );
  }

  Color _statusColor(SyncStatus s) {
    switch (s) {
      case SyncStatus.hosting:
      case SyncStatus.connected:
        return Pal.green;
      case SyncStatus.connecting:
      case SyncStatus.reconnecting:
        return Pal.amber;
      case SyncStatus.error:
        return Pal.red;
      case SyncStatus.idle:
        return Pal.dim;
    }
  }

  @override
  Widget build(BuildContext context) {
    final MultiCamSync s = widget.sync;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(14),
      child: StreamBuilder<SyncStatus>(
        stream: s.statusStream,
        initialData: s.status,
        builder: (BuildContext context, AsyncSnapshot<SyncStatus> snap) {
          final SyncStatus st = snap.data ?? s.status;
          final bool active = s.isActive;
          final bool running = s.role != null;
          final bool trouble = st == SyncStatus.reconnecting || st == SyncStatus.error;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Row(
                children: <Widget>[
                  const Icon(Icons.hub, color: Pal.cyan, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text('MULTI-CAM SYNC',
                        style: ts(13, color: Pal.cyan, w: FontWeight.w900, ls: 1.4)),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: tint(widget.isPro ? Pal.amber : Pal.dim, 0.2),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(widget.isPro ? 'PRO · 10 DEVICES' : 'FREE · 2 DEVICES',
                        style: ts(9,
                            color: widget.isPro ? Pal.amber : Pal.ink,
                            w: FontWeight.w900,
                            ls: 1)),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, color: Pal.dim),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              if (!widget.isPro)
                Text('Free tier: host + 1 phone. Turn on PRO in the profile drawer for all 10.',
                    style: ts(9.5, color: Pal.dim)),
              const SizedBox(height: 6),
              // Live connection banner
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: tint(_statusColor(st), 0.15),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: tint(_statusColor(st), 0.8)),
                ),
                child: Row(children: <Widget>[
                  Icon(active ? Icons.wifi : Icons.wifi_off, size: 16, color: _statusColor(st)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                        s.statusMessage.isEmpty ? 'SINGLE-PHONE MODE (not connected)' : s.statusMessage,
                        style: ts(10.5, color: _statusColor(st), w: FontWeight.w800)),
                  ),
                  if (s.role == SyncRole.join && active)
                    Text('${s.clockOffsetMs} ms offset', style: ts(9, color: Pal.dim)),
                ]),
              ),
              const SizedBox(height: 8),
              Row(children: <Widget>[
                _roleChip('HOST (CAM 1)', _host, () => setState(() => _host = true)),
                const SizedBox(width: 8),
                _roleChip('JOIN CAM', !_host, () => setState(() => _host = false)),
              ]),
              const SizedBox(height: 8),
              TextField(
                controller: _name,
                enabled: !running,
                style: ts(13),
                decoration: InputDecoration(
                  labelText: 'Device name',
                  isDense: true,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                ),
              ),
              if (!_host) ...<Widget>[
                const SizedBox(height: 8),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: TextField(
                        controller: _ip,
                        enabled: !running,
                        keyboardType: TextInputType.number,
                        style: ts(13),
                        decoration: InputDecoration(
                          labelText: 'Host IP (shown on the host phone)',
                          isDense: true,
                          border:
                              OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    DropdownButton<int>(
                      value: _pref,
                      dropdownColor: const Color(0xFF101B2C),
                      items: <DropdownMenuItem<int>>[
                        DropdownMenuItem<int>(value: 0, child: Text('AUTO CAM', style: ts(11))),
                        for (int i = 2; i <= MultiCamSync.maxDevices; i++)
                          DropdownMenuItem<int>(value: i, child: Text('CAM $i', style: ts(11))),
                      ],
                      onChanged: running ? null : (int? v) => setState(() => _pref = v ?? 0),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 8),
              Row(
                children: <Widget>[
                  Expanded(
                    child: FilledButton(
                      onPressed: _busy ? null : (running ? () => _stop() : _start),
                      child: Text(
                          running ? 'DISCONNECT' : (_host ? 'START HOSTING' : 'CONNECT'),
                          style: ts(12, color: Colors.black, w: FontWeight.w900, ls: 1)),
                    ),
                  ),
                  if (trouble) ...<Widget>[
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => _stop(close: true),
                        child: Text('CONTINUE SOLO', style: ts(11, w: FontWeight.w900)),
                      ),
                    ),
                  ],
                ],
              ),
              if (_host && _addrs.isNotEmpty) ...<Widget>[
                const SizedBox(height: 6),
                Text('Other phones join one of these (tap to copy):',
                    style: ts(10, color: Pal.dim)),
                Wrap(
                  spacing: 6,
                  children: _addrs
                      .map((String a) => ActionChip(
                            label: Text(a, style: ts(11, color: Pal.green, w: FontWeight.w800)),
                            onPressed: () {
                              Clipboard.setData(ClipboardData(text: a));
                              ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text('Copied $a')));
                            },
                          ))
                      .toList(),
                ),
              ],
              if (_err.isNotEmpty) ...<Widget>[
                const SizedBox(height: 4),
                Text(_err, style: ts(10.5, color: Pal.amber)),
              ],
              const SizedBox(height: 8),
              StreamBuilder<List<CamInfo>>(
                stream: s.roster,
                initialData: s.devices,
                builder: (BuildContext context, AsyncSnapshot<List<CamInfo>> rs) {
                  final List<CamInfo> list = rs.data ?? const <CamInfo>[];
                  return Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: list
                        .map((CamInfo c) => Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              decoration: panelDeco(
                                  radius: 12, border: c.cam == s.camNumber ? Pal.cyan : null),
                              child: Text('${c.isHost ? '★ ' : ''}${c.label} · ${c.name}',
                                  style: ts(10, w: FontWeight.w800)),
                            ))
                        .toList(),
                  );
                },
              ),
              const SizedBox(height: 8),
              Text('CAMERA ANGLE (one tap)', style: ts(9.5, color: Pal.dim, ls: 1.2)),
              Wrap(
                spacing: 6,
                children: ViewAngle.values
                    .map((ViewAngle v) => ChoiceChip(
                          label: Text(v.shortLabel,
                              style: ts(10, color: _view == v ? Colors.black : Pal.ink)),
                          selected: _view == v,
                          selectedColor: Pal.cyan,
                          onSelected: (bool sel) {
                            setState(() => _view = v);
                            widget.onView(v, _allPhones && active);
                          },
                        ))
                    .toList(),
              ),
              Row(children: <Widget>[
                Switch(
                  value: _allPhones,
                  onChanged: active ? (bool v) => setState(() => _allPhones = v) : null,
                ),
                Expanded(
                  child: Text('Apply angle to ALL connected phones',
                      style: ts(10.5, color: active ? Pal.ink : Pal.dim)),
                ),
              ]),
              Row(
                children: <Widget>[
                  _trigBtn('RELEASE', Pal.cyan, SyncEventType.release, active),
                  _trigBtn('IMPACT', Pal.red, SyncEventType.impact, active),
                  _trigBtn('HIGHLIGHT', Pal.amber, SyncEventType.highlight, active),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}

// ============================================================================
//  Video upload: mark release + impact frames -> ball speed -> trajectory + DRS
// ============================================================================

class VideoAnalysisScreen extends StatefulWidget {
  final String path;
  final double pitchM;
  const VideoAnalysisScreen({super.key, required this.path, required this.pitchM});
  @override
  State<VideoAnalysisScreen> createState() => _VideoAnalysisScreenState();
}

class _VideoAnalysisScreenState extends State<VideoAnalysisScreen> {
  VideoPlayerController? _c;
  Duration? _rel;
  Duration? _imp;
  Duration? _bncT;
  Offset? _relPt;
  Offset? _bncPt;
  Offset? _impPt;
  int _tap = 0; // 0 none, 1 release, 2 bounce, 3 impact
  double _fps = 30;
  bool _aiBusy = false;
  String _aiStatus = '';

  Future<void> _runAutoAiTrack() async {
    final VideoPlayerController? c = _c;
    if (c == null || !c.value.isInitialized || _aiBusy) return;
    setState(() {
      _aiBusy = true;
      _aiStatus = 'Starting AI...';
    });
    try {
      final TrackedDelivery? d = await VideoAiTracker.analyze(
        videoPath: widget.path,
        cal: _cal(c),
        durationMs: c.value.duration.inMilliseconds,
        onProgress: (String s) {
          if (mounted) setState(() => _aiStatus = s);
        },
      );
      if (!mounted) return;
      if (d == null) {
        setState(() {
          _aiBusy = false;
          _aiStatus = 'Ball not found clearly';
        });
        return;
      }
      setState(() {
        _rel = Duration(microseconds: (d.points.first.tSec * 1000000).round());
        _imp = Duration(microseconds: (d.points.last.tSec * 1000000).round());
        _relPt = Offset(d.points.first.x, d.points.first.y);
        _impPt = Offset(d.points.last.x, d.points.last.y);
        if (d.points.length >= 3) {
          final mid = d.points[d.points.length ~/ 2];
          _bncT = Duration(microseconds: (mid.tSec * 1000000).round());
          _bncPt = Offset(mid.x, mid.y);
        }
        _aiBusy = false;
        _aiStatus = 'Done! ${d.speedKmh.toStringAsFixed(1)} km/h';
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _aiBusy = false;
          _aiStatus = 'AI error: $e';
        });
      }
    }
  }
  String _err = '';

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final VideoPlayerController c = VideoPlayerController.file(File(widget.path));
    _c = c;
    try {
      await c.initialize();
      c.addListener(_tick);
      if (mounted) setState(() {});
    } catch (_) {
      if (mounted) setState(() => _err = 'This video cannot be played.');
    }
  }

  void _tick() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _c?.removeListener(_tick);
    _c?.dispose();
    super.dispose();
  }

  Future<void> _step(int frames) async {
    final VideoPlayerController? c = _c;
    if (c == null) return;
    await c.pause();
    final int us = (frames * 1000000 / _fps).round();
    Duration p = c.value.position + Duration(microseconds: us);
    if (p < Duration.zero) p = Duration.zero;
    if (p > c.value.duration) p = c.value.duration;
    await c.seekTo(p);
  }

  PitchCalibration _cal(VideoPlayerController c) =>
      PitchCalibration(pitchM: widget.pitchM, screenAspect: c.value.aspectRatio);

  /// Tracked geometry from the marked frames (positions optional: defaults to the centre line).
  TrackedDelivery? get _td {
    final Duration? r = _rel;
    final Duration? i = _imp;
    final VideoPlayerController? c = _c;
    if (r == null || i == null || c == null || !c.value.isInitialized) return null;
    final PitchCalibration cal = _cal(c);
    final Offset rp = _relPt ?? Offset(0.5, cal.yOfZ(widget.pitchM - 1.0, true));
    final Offset ip = _impPt ?? Offset(0.5, cal.yOfZ(0.0, true));
    final Offset? bp = _bncPt;
    final Duration? bt = _bncT;
    final TrackedDelivery? d = BallTracker.fromMarks(
      cal,
      release: MarkPoint(rp.dx, rp.dy, r.inMicroseconds / 1000000.0),
      bounce: (bp != null && bt != null && bt > r && bt < i)
          ? MarkPoint(bp.dx, bp.dy, bt.inMicroseconds / 1000000.0)
          : null,
      impact: MarkPoint(ip.dx, ip.dy, i.inMicroseconds / 1000000.0),
    );
    if (d == null || d.speedKmh < 20 || d.speedKmh > 175) return null;
    return d;
  }

  double? get _kmh => _td?.speedKmh;

  void _onTap(Offset p, Size sz, Duration pos) {
    if (_tap == 0 || sz.width <= 0 || sz.height <= 0) return;
    final Offset n = Offset(clampD(p.dx / sz.width, 0, 1), clampD(p.dy / sz.height, 0, 1));
    setState(() {
      if (_tap == 1) {
        _relPt = n;
        _rel = pos;
      } else if (_tap == 2) {
        _bncPt = n;
        _bncT = pos;
      } else {
        _impPt = n;
        _imp = pos;
      }
      _tap = 0;
    });
  }

  Widget _videoWithMarks(VideoPlayerController c) {
    return LayoutBuilder(
      builder: (BuildContext ctx, BoxConstraints bc) {
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (TapDownDetails d) =>
              _onTap(d.localPosition, Size(bc.maxWidth, bc.maxHeight), c.value.position),
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              VideoPlayer(c),
              IgnorePointer(
                child: CustomPaint(
                  painter: _MarksPainter(
                      cal: _cal(c), rel: _relPt, bnc: _bncPt, imp: _impPt, tapMode: _tap),
                  size: Size.infinite,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  String _fmt(Duration? d) => d == null ? '--' : '${(d.inMilliseconds / 1000).toStringAsFixed(3)} s';

  Widget _btn(String label, Color col, VoidCallback? onTap) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: OutlinedButton(
        onPressed: onTap,
        style: OutlinedButton.styleFrom(side: BorderSide(color: tint(col, 0.8))),
        child: Text(label, style: ts(11, color: col, w: FontWeight.w900, ls: 0.8)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final VideoPlayerController? c = _c;
    final bool ready = c != null && c.value.isInitialized;
    final double? kmh = _kmh;
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Row(
          children: <Widget>[
            Expanded(
              child: Column(
                children: <Widget>[
                  Expanded(
                    child: Center(
                      child: _err.isNotEmpty
                          ? Text(_err, style: ts(13, color: Pal.red))
                          : (!ready
                              ? const CircularProgressIndicator()
                              : AspectRatio(
                                  aspectRatio: c!.value.aspectRatio,
                                  child: _videoWithMarks(c!),
                                )),
                    ),
                  ),
                  if (ready)
                    Row(
                      children: <Widget>[
                        IconButton(
                          icon: Icon(c!.value.isPlaying ? Icons.pause : Icons.play_arrow,
                              color: Pal.cyan),
                          onPressed: () => c!.value.isPlaying ? c!.pause() : c!.play(),
                        ),
                        Expanded(
                          child: Slider(
                            value: clampD(c!.value.position.inMilliseconds.toDouble(), 0,
                                max(1, c!.value.duration.inMilliseconds.toDouble())),
                            min: 0,
                            max: max(1, c!.value.duration.inMilliseconds.toDouble()),
                            onChanged: (double v) =>
                                c!.seekTo(Duration(milliseconds: v.round())),
                          ),
                        ),
                        Text(_fmt(c!.value.position), style: ts(10, color: Pal.dim)),
                        const SizedBox(width: 8),
                      ],
                    ),
                ],
              ),
            ),
            Container(
              width: 240,
              padding: const EdgeInsets.all(10),
              decoration: panelDeco(radius: 0),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        IconButton(
                          icon: const Icon(Icons.arrow_back, color: Pal.dim),
                          onPressed: () => Navigator.of(context).pop(),
                        ),
                        Expanded(
                          child: Text('VIDEO SPEED + DRS',
                              style: ts(11, color: Pal.cyan, w: FontWeight.w900, ls: 1.2)),
                        ),
                      ],
                    ),
                    Text(
                        'Step to the frame where the ball leaves the hand, tap MARK RELEASE. Then step to the frame where it reaches the stumps / bat, tap MARK IMPACT.',
                        style: ts(9, color: Pal.dim)),
                    const SizedBox(height: 6),
                    Row(
                      children: <Widget>[
                        Text('FPS', style: ts(10, color: Pal.dim)),
                        const SizedBox(width: 6),
                        for (final double f in <double>[30, 60])
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: ChoiceChip(
                              label: Text('${f.round()}',
                                  style: ts(10, color: _fps == f ? Colors.black : Pal.ink)),
                              selected: _fps == f,
                              selectedColor: Pal.cyan,
                              onSelected: (bool v) => setState(() => _fps = f),
                            ),
                          ),
                      ],
                    ),
                    Row(
                      children: <Widget>[
                        Expanded(child: _btn('◀ 1 FRAME', Pal.ink, ready ? () => _step(-1) : null)),
                        const SizedBox(width: 6),
                        Expanded(child: _btn('1 FRAME ▶', Pal.ink, ready ? () => _step(1) : null)),
                      ],
                    ),
                    _btn(_aiBusy ? _aiStatus : 'AUTO AI TRACK', Pal.amber,
                ready && !_aiBusy ? _runAutoAiTrack : null),
            if (_aiStatus.isNotEmpty && !_aiBusy)
              Text(_aiStatus, style: ts(9.5, color: Pal.amber)),
            const SizedBox(height: 6),
            _btn('MARK RELEASE', Pal.cyan,
                        ready ? () => setState(() => _rel = c!.value.position) : null),
                    Text('Release: ${_fmt(_rel)}', style: ts(10)),
                    _btn('MARK IMPACT', Pal.red,
                        ready ? () => setState(() => _imp = c!.value.position) : null),
                    Text('Impact: ${_fmt(_imp)}', style: ts(10)),
                    const SizedBox(height: 4),
                    Text('TAP-TO-TRACK: pause on a frame, pick a point type, then tap the ball.',
                        style: ts(9, color: Pal.dim)),
                    Row(
                      children: <Widget>[
                        Expanded(child: _btn(_tap == 1 ? 'TAP...' : 'REL PT', Pal.cyan,
                            ready ? () => setState(() => _tap = 1) : null)),
                        const SizedBox(width: 4),
                        Expanded(child: _btn(_tap == 2 ? 'TAP...' : 'BOUNCE', Pal.amber,
                            ready ? () => setState(() => _tap = 2) : null)),
                        const SizedBox(width: 4),
                        Expanded(child: _btn(_tap == 3 ? 'TAP...' : 'IMPACT PT', Pal.red,
                            ready ? () => setState(() => _tap = 3) : null)),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: panelDeco(radius: 10),
                      child: Column(
                        children: <Widget>[
                          Text('BALL SPEED (avg, release to impact)',
                              textAlign: TextAlign.center, style: ts(8.5, color: Pal.dim)),
                          Text(kmh == null ? '--' : '${kmh.toStringAsFixed(1)} km/h',
                              style: ts(22, color: Pal.amber, w: FontWeight.w900, ls: 0)),
                          Text('pitch ${widget.pitchM.toStringAsFixed(2)} m', style: ts(8.5, color: Pal.dim)),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    FilledButton(
                      onPressed: kmh == null ? null : () => Navigator.of(context).pop(_td),
                      child: Text('RUN TRAJECTORY + DRS',
                          style: ts(11, color: Colors.black, w: FontWeight.w900)),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ============================================================================
//  IPL-style milestone broadcast card (Pro)
// ============================================================================

class Milestone {
  final String team;
  final String tag;
  final String badge;
  final String name;
  final String age;
  final String role;
  final String? photoPath;
  final String line1;
  final String line2;
  final String topSpeed;
  const Milestone({
    required this.team,
    required this.tag,
    required this.badge,
    required this.name,
    required this.age,
    required this.role,
    required this.photoPath,
    required this.line1,
    required this.line2,
    required this.topSpeed,
  });

  String get summary =>
      'CricPrism milestone [$team]: $name ($role, age $age) $badge - $line1, $line2, top speed $topSpeed';
}

class MilestoneCard extends StatelessWidget {
  final Milestone m;
  const MilestoneCard({super.key, required this.m});

  String get _cardTitle => '${m.team} · MILESTONE';

  @override
  Widget build(BuildContext context) {
    final Size size = MediaQuery.of(context).size;
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(8),
      child: Container(
        width: min(size.width * 0.9, 640.0),
        height: min(size.height * 0.88, 300.0),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: <Color>[Color(0xFF0B2A6F), Color(0xFF3A0F6E), Color(0xFF12041F)],
          ),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Pal.amber, width: 2),
          boxShadow: <BoxShadow>[
            BoxShadow(color: tint(Pal.amber, 0.45), blurRadius: 28, spreadRadius: 1),
          ],
        ),
        child: Column(
          children: <Widget>[
            Row(
              children: <Widget>[
                Text('CRICPRISM', style: ts(12, color: Pal.amber, w: FontWeight.w900, ls: 3)),
                const Spacer(),
                Text('$_cardTitle', style: ts(10, color: Pal.ink, w: FontWeight.w800, ls: 2)),
              ],
            ),
            const SizedBox(height: 8),
            Expanded(
              child: Row(
                children: <Widget>[
                  Container(
                    padding: const EdgeInsets.all(3),
                    decoration: const BoxDecoration(shape: BoxShape.circle, color: Pal.amber),
                    child: profileAvatar(m.name, m.photoPath, 52),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Text(m.name.toUpperCase(),
                              style: ts(24, w: FontWeight.w900, ls: 1.5)),
                        ),
                        const SizedBox(height: 2),
                        Text('${m.role.toUpperCase()} · AGE ${m.age}${m.tag.isEmpty ? '' : ' · ${m.tag}'}',
                            style: ts(11, color: Pal.cyan, w: FontWeight.w800, ls: 1.2)),
                        const SizedBox(height: 10),
                        Text(m.line1, style: ts(26, w: FontWeight.w900, ls: 0)),
                        const SizedBox(height: 4),
                        Text(m.line2, style: ts(11.5, color: Pal.ink, w: FontWeight.w700)),
                        const SizedBox(height: 4),
                        Text('TOP SPEED ${m.topSpeed}',
                            style: ts(10.5, color: Pal.amber, w: FontWeight.w800, ls: 1)),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                    decoration: BoxDecoration(
                      color: Pal.amber,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Text(m.badge,
                        style: ts(40, color: Colors.black, w: FontWeight.w900, ls: 1)),
                  ),
                ],
              ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: <Widget>[
                TextButton.icon(
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: m.summary));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Summary copied - paste it anywhere to share.')),
                    );
                  },
                  icon: const Icon(Icons.copy, size: 16),
                  label: const Text('COPY TO SHARE'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text('DONE', style: ts(12, color: Colors.black, w: FontWeight.w900)),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Draws the pitch corridor and the marked release / bounce / impact points on the paused frame.
class _MarksPainter extends CustomPainter {
  final PitchCalibration cal;
  final Offset? rel;
  final Offset? bnc;
  final Offset? imp;
  final int tapMode;
  _MarksPainter(
      {required this.cal, required this.rel, required this.bnc, required this.imp, required this.tapMode});

  @override
  void paint(Canvas canvas, Size size) {
    final Rect box = Rect.fromLTRB(size.width * cal.boxL, size.height * cal.boxT,
        size.width * cal.boxR, size.height * cal.boxB);
    canvas.drawRect(
      box,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = tint(Pal.cyan, 0.5),
    );
    void mark(Offset? p, Color c, String label) {
      if (p == null) return;
      final Offset o = Offset(p.dx * size.width, p.dy * size.height);
      canvas.drawCircle(
          o,
          9,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..color = c);
      canvas.drawCircle(o, 2.5, Paint()..color = c);
      drawText(canvas, label, o.translate(12, -6), color: c, size: 9.5);
    }

    mark(rel, Pal.cyan, 'RELEASE');
    mark(bnc, Pal.amber, 'BOUNCE');
    mark(imp, Pal.red, 'IMPACT');
    if (tapMode != 0) {
      drawText(
          canvas,
          tapMode == 1
              ? 'TAP THE BALL AT RELEASE'
              : (tapMode == 2 ? 'TAP THE BOUNCE SPOT' : 'TAP THE IMPACT POINT'),
          Offset(size.width / 2, 8),
          color: Pal.amber,
          size: 11,
          align: TextAlign.center,
          letter: 1.2);
    }
  }

  @override
  bool shouldRepaint(covariant _MarksPainter old) => true;
}
