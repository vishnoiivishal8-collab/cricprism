import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';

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
  runApp(const CricPrismApp());
}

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

enum AppMode { match, practice }
enum ViewAngle { frontOn, stumpCam, sideOn, aerial }

extension ViewAngleX on ViewAngle {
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

  static const CameraRig frontOn = CameraRig(
      pos: Vec3(0, 4.4, 27), target: Vec3(0, 0, 4), up: Vec3(0, 1, 0), vfov: 56, gain: 2.0);
  static const CameraRig stumpCam = CameraRig(
      pos: Vec3(0, 0.75, -2.2), target: Vec3(0, 1.2, 12), up: Vec3(0, 1, 0), vfov: 50, gain: 1.6);
  static const CameraRig sideOn = CameraRig(
      pos: Vec3(26, 1.8, 10), target: Vec3(0, 1.8, 10), up: Vec3(0, 1, 0), vfov: 27, gain: 1.0);
  static const CameraRig aerial = CameraRig(
      pos: Vec3(0, 34, 10), target: Vec3(0, 0, 10), up: Vec3(-1, 0, 0), vfov: 21, gain: 3.0);

  static CameraRig of(ViewAngle v) => switch (v) {
        ViewAngle.frontOn => frontOn,
        ViewAngle.stumpCam => stumpCam,
        ViewAngle.sideOn => sideOn,
        ViewAngle.aerial => aerial,
      };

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
class BallOutcome {
  final int runs;
  final bool wicket;
  final bool wide;
  const BallOutcome({this.runs = 0, this.wicket = false, this.wide = false});
  static const BallOutcome wicketBall = BallOutcome(wicket: true);
}

class Delivery {
  final int id;
  final double releaseSpeed;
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
  final String wicketKind;
  final bool isOpticalLive;
  String outcome = '-';

  Delivery({
    required this.id,
    required this.releaseSpeed,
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
    required this.wicketKind,
    this.isOpticalLive = false,
  });

  String get swingLabel =>
      '${swingDeg.abs().toStringAsFixed(1)}° ${swingDeg >= 0 ? 'AWAY' : 'IN'}${wear == BallWear.reverse ? ' REV' : ''}';
  String get seamLabel => '${seamMm.abs().round()} mm';
}

class PhysicsEngine {
  static Delivery generate({
    required Random rnd,
    required int id,
    required BallWear wear,
    required PitchCond pitch,
    required double target,
    double? measuredOpticalSpeed,
    double? measuredLineX,
    BallOutcome? outcome,
  }) {
    double gauss() => (rnd.nextDouble() + rnd.nextDouble() + rnd.nextDouble() - 1.5) / 1.5;
    final double speed = measuredOpticalSpeed != null
        ? (clampD(measuredOpticalSpeed, 60, 158) * 10).round() / 10
        : (clampD(target + gauss() * 9, 115, 152) * 10).round() / 10;

    final double dropBase = switch (pitch) {
      PitchCond.greenSeamer => 0.082,
      PitchCond.hardBouncy => 0.072,
      PitchCond.dryDusty => 0.104,
      PitchCond.cracked => 0.095,
    };
    final double pitchSpeed = speed * (1 - dropBase);

    String kind = '';
    bool biasStumps = false;
    if (outcome != null && outcome.wicket) {
      final double r = rnd.nextDouble();
      kind = r < 0.35 ? 'BOWLED' : (r < 0.60 ? 'LBW' : 'CAUGHT');
      biasStumps = kind != 'CAUGHT';
    }

    final double zb = biasStumps ? (0.8 + rnd.nextDouble() * 4.5) : (0.6 + rnd.nextDouble() * 9.2);
    final PitchLength len = zb < 2.0
        ? PitchLength.yorker
        : (zb < 4.0
            ? PitchLength.full
            : (zb < 6.0
                ? PitchLength.good
                : (zb < 8.0 ? PitchLength.shortPitch : PitchLength.bouncer)));

    final double xr = -0.1 + rnd.nextDouble() * 0.5;
    final double yr = 2.0 + rnd.nextDouble() * 0.28;
    final double xb = measuredLineX != null
        ? clampD(measuredLineX, -0.85, 0.95)
        : (biasStumps
            ? clampD(gauss() * 0.08, -0.11, 0.11)
            : clampD(0.10 + gauss() * 0.38, -0.85, 0.95));
    final LineCorridor line = xb > 0.15
        ? LineCorridor.outsideOff
        : (xb < -0.15 ? LineCorridor.downLeg : LineCorridor.stumps);

    final double maxSw = switch (wear) {
      BallWear.brandNew => 2.6,
      BallWear.semiWorn => 1.7,
      BallWear.reverse => 3.4,
      BallWear.deteriorated => 0.7,
    };
    final double swingExp = wear == BallWear.reverse ? 3.6 : 1.9;
    final double swingDeg = (rnd.nextBool() ? 1.0 : -1.0) * maxSw * (0.4 + 0.6 * rnd.nextDouble());
    final double swingM = (19.1 - zb) * tan(swingDeg * pi / 180.0) * 0.5;

    final double seamBase = switch (pitch) {
      PitchCond.greenSeamer => 32.0,
      PitchCond.hardBouncy => 14.0,
      PitchCond.dryDusty => 8.0,
      PitchCond.cracked => 38.0,
    };
    final double seamMm = seamBase * (0.5 + rnd.nextDouble()) * (rnd.nextBool() ? 1.0 : -1.0);
    final double seamM = seamMm / 1000.0 * 2.2;
    final double slopeM = clampD((xb - xr) / (19.1 - zb) * zb * 0.9, -0.6, 0.6);

    final double bf = pitch == PitchCond.hardBouncy ? 1.22 : (pitch == PitchCond.dryDusty ? 0.80 : 1.0);
    final double finalY = biasStumps ? 0.38 : clampD((0.05 + zb * 0.105) * bf, 0.05, 2.1);
    final double finalX = biasStumps ? clampD(xb * 0.5, -0.09, 0.09) : (xb + slopeM + seamM);
    final bool hits = finalX.abs() <= 0.1143 && finalY <= 0.711;
    final double impactX = zb > 1.2 ? xb + (finalX - xb) * ((zb - 1.2) / zb) : xb;

    int coach = (100 - (speed - target).abs() * 1.4 - (xb - 0.1).abs() * 35).round();
    if (hits) coach += 6;
    coach = clampI(coach, 42, 99);
    final String tip = coach >= 85
        ? 'Elite corridor delivery — upright seam and strong front-knee brace.'
        : (xb > 0.35
            ? 'Slightly wide — align front shoulder toward off-stump.'
            : 'Good rhythm — snap the wrist behind the ball for late swing.');

    return Delivery(
      id: id,
      releaseSpeed: speed,
      pitchSpeed: pitchSpeed,
      length: len,
      line: line,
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
      coach: coach,
      tip: tip,
      hasEdge: kind == 'CAUGHT' || rnd.nextDouble() < 0.12,
      wicketKind: kind,
      isOpticalLive: measuredOpticalSpeed != null,
    );
  }
}

class TrajectoryPath {
  static const int pre = 40;
  static const int post = 26;
  final List<Vec3> pts;
  const TrajectoryPath(this.pts);
  int get bounceIndex => pre;

  factory TrajectoryPath.build(Delivery d) {
    final List<Vec3> pts = <Vec3>[];
    const double zr = 19.1;
    final double xAim = d.bounceX - d.swingM;
    for (int i = 0; i <= pre; i++) {
      final double s = i / pre;
      pts.add(Vec3(
        d.releaseX + (xAim - d.releaseX) * s + d.swingM * pow(s, d.swingExp),
        d.releaseY * (1 - pow(s, 1.7)),
        zr + (d.bounceZ - zr) * s,
      ));
    }
    for (int i = 1; i <= post; i++) {
      final double s = i / post;
      pts.add(Vec3(
        d.bounceX + d.slopeM * s + d.seamM * (1 - (1 - s) * (1 - s)),
        d.finalY * (1 - pow(1 - s, 1.8)),
        d.bounceZ * (1 - s),
      ));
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
    final Light pL = d.bounceX < -0.14 ? Light.red : Light.green;
    final String pT = d.bounceX < -0.14 ? 'OUTSIDE LEG' : 'IN LINE';
    final Light iL = d.impactX.abs() <= 0.13 ? Light.green : Light.red;
    final String iT = d.impactX.abs() <= 0.13 ? 'IN LINE' : 'OUTSIDE';
    final Light wL = d.hitsStumps ? Light.green : Light.red;
    final String wT = d.hitsStumps ? 'HITTING' : 'MISSING';

    final bool isOut = !d.hasEdge && pL == Light.green && iL == Light.green && wL == Light.green;
    final String verdict = d.hasEdge
        ? (d.wicketKind == 'CAUGHT' ? 'OUT · CAUGHT BEHIND' : 'NOT OUT · BAT EDGE')
        : (isOut ? 'OUT · LBW' : 'NOT OUT');
    final Color vc = verdict.startsWith('OUT') ? Pal.red : Pal.green;
    return DrsResult(
      pitching: pL,
      impact: iL,
      wickets: wL,
      pitchingText: pT,
      impactText: iT,
      wicketsText: wT,
      verdict: verdict,
      verdictColor: vc,
      speech: 'DRS Review. Pitching $pT, Impact $iT, Wickets $wT. Decision: $verdict.',
    );
  }
}

class Batter {
  String name;
  int runs = 0;
  int balls = 0;
  int fours = 0;
  int sixes = 0;
  Batter(this.name);
  double get sr => balls == 0 ? 0.0 : runs * 100.0 / balls;
}

class Bowler {
  String name;
  int legalBalls = 0;
  int runs = 0;
  int wickets = 0;
  Bowler(this.name);
  String get overs => '${legalBalls ~/ 6}.${legalBalls % 6}';
  double get eco => legalBalls == 0 ? 0.0 : runs * 6.0 / legalBalls;
}

class BallDot {
  final String label;
  final Color color;
  const BallDot(this.label, this.color);
}
class UserProfile {
  final String name;
  final String phone;
  final String gmail;
  const UserProfile({required this.name, required this.phone, required this.gmail});
}

class CricPrismApp extends StatefulWidget {
  const CricPrismApp({super.key});

  @override
  State<CricPrismApp> createState() => _CricPrismAppState();
}

class _CricPrismAppState extends State<CricPrismApp> {
  UserProfile? _user;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'CricPrism',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(scaffoldBackgroundColor: Colors.black),
      home: _user == null
          ? LoginOtpScreen(onVerified: (UserProfile p) => setState(() => _user = p))
          : CricPrismHome(
              user: _user!,
              onLogout: () => setState(() => _user = null),
            ),
    );
  }
}

class LoginOtpScreen extends StatefulWidget {
  final ValueChanged<UserProfile> onVerified;
  const LoginOtpScreen({super.key, required this.onVerified});

  @override
  State<LoginOtpScreen> createState() => _LoginOtpScreenState();
}

class _LoginOtpScreenState extends State<LoginOtpScreen> {
  final TextEditingController _nameCtrl = TextEditingController(text: 'Vishal');
  final TextEditingController _phoneCtrl = TextEditingController();
  final TextEditingController _gmailCtrl = TextEditingController();
  final TextEditingController _otpCtrl = TextEditingController();
  final FlutterTts _tts = FlutterTts();

  String? _generatedOtp;
  String? _errorMsg;

  Future<void> _sendOtp() async {
    final String phone = _phoneCtrl.text.trim();
    final String gmail = _gmailCtrl.text.trim();
    if (phone.length < 10 || !gmail.contains('@')) {
      setState(() => _errorMsg = 'Enter valid 10-digit Mobile Number & Gmail ID.');
      return;
    }
    final String code = (1000 + Random().nextInt(9000)).toString();
    setState(() {
      _generatedOtp = code;
      _errorMsg = null;
    });
    try {
      await _tts.setLanguage('en-US');
      await _tts.speak('Your CricPrism verification O T P is $code');
    } catch (_) {}
  }

  void _verifyOtp() {
    if (_generatedOtp == null) {
      setState(() => _errorMsg = 'Tap SEND OTP first.');
      return;
    }
    if (_otpCtrl.text.trim() == _generatedOtp) {
      widget.onVerified(UserProfile(
        name: _nameCtrl.text.trim().isEmpty ? 'Athlete' : _nameCtrl.text.trim(),
        phone: '+91 ${_phoneCtrl.text.trim()}',
        gmail: _gmailCtrl.text.trim(),
      ));
    } else {
      setState(() => _errorMsg = 'Invalid OTP. Please check the 4-digit code.');
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _phoneCtrl.dispose();
    _gmailCtrl.dispose();
    _otpCtrl.dispose();
    _tts.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF040912),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Container(
            width: 540,
            padding: const EdgeInsets.all(18),
            decoration: panelDeco(radius: 18, border: Pal.cyan),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    const Icon(Icons.sports_cricket, color: Pal.cyan, size: 24),
                    const SizedBox(width: 8),
                    Text('CRICPRISM · ATHLETE LOGIN',
                        style: ts(16, color: Pal.cyan, w: FontWeight.w900, ls: 1.5)),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: TextField(
                        controller: _nameCtrl,
                        style: ts(12),
                        decoration: const InputDecoration(
                          labelText: 'Player Name',
                          prefixIcon: Icon(Icons.person, size: 18, color: Pal.cyan),
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: _phoneCtrl,
                        keyboardType: TextInputType.phone,
                        maxLength: 10,
                        style: ts(12),
                        decoration: const InputDecoration(
                          labelText: 'Mobile Number (+91)',
                          counterText: '',
                          prefixIcon: Icon(Icons.phone_android, size: 18, color: Pal.green),
                          isDense: true,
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
                      child: TextField(
                        controller: _gmailCtrl,
                        keyboardType: TextInputType.emailAddress,
                        style: ts(12),
                        decoration: const InputDecoration(
                          labelText: 'Gmail ID (example@gmail.com)',
                          prefixIcon: Icon(Icons.email, size: 18, color: Pal.amber),
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Pal.cyan,
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                      ),
                      onPressed: _sendOtp,
                      child: Text('SEND OTP', style: ts(11, color: Colors.black, w: FontWeight.w900)),
                    ),
                  ],
                ),
                if (_generatedOtp != null) ...<Widget>[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(
                      color: tint(Pal.green, 0.2),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Pal.green),
                    ),
                    child: Text('SMS / GMAIL OTP CODE: $_generatedOtp',
                        style: ts(12, color: Pal.green, w: FontWeight.w900, ls: 1.5)),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: TextField(
                          controller: _otpCtrl,
                          keyboardType: TextInputType.number,
                          maxLength: 4,
                          style: ts(14, w: FontWeight.w900, ls: 3),
                          decoration: const InputDecoration(
                            labelText: 'Enter 4-Digit OTP',
                            counterText: '',
                            prefixIcon: Icon(Icons.lock_open, size: 18, color: Pal.purple),
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Pal.green,
                          foregroundColor: Colors.black,
                          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
                        ),
                        onPressed: _verifyOtp,
                        child: Text('VERIFY & ENTER', style: ts(11.5, color: Colors.black, w: FontWeight.w900)),
                      ),
                    ],
                  ),
                ],
                if (_errorMsg != null) ...<Widget>[
                  const SizedBox(height: 8),
                  Text(_errorMsg!, style: ts(11, color: Pal.red)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
                    ),
                  ),
                ),
                Positioned(
                  top: 54,
                  right: 8,
                  child: SizedBox(
                    width: 96,
                    child: Column(
                      children: <Widget>[
                        _btn(_opticalRadarOn ? 'RADAR ON' : 'RADAR OFF', _opticalRadarOn ? Pal.green : Pal.dim,
                            () => setState(() => _opticalRadarOn = !_opticalRadarOn)),
                        if (_mode == AppMode.match) ...<Widget>[
                          Row(children: <Widget>[
                            _qBtn('0', Pal.dim, () => _bowl(const BallOutcome(runs: 0))),
                            _qBtn('1', Pal.cyan, () => _bowl(const BallOutcome(runs: 1))),
                          ]),
                          Row(children: <Widget>[
                            _qBtn('4', Pal.green, () => _bowl(const BallOutcome(runs: 4))),
                            _qBtn('6', Pal.purple, () => _bowl(const BallOutcome(runs: 6))),
                          ]),
                          Row(children: <Widget>[
                            _qBtn('OUT', Pal.red, () => _bowl(BallOutcome.wicketBall)),
                            _qBtn('DRS', Pal.amber, _openDrs),
                          ]),
                        ] else ...<Widget>[
                          _btn('TEST BALL', Pal.cyan, () => _bowl(null)),
                          _btn('DRS', Pal.amber, _openDrs),
                        ],
                      ],
                    ),
                  ),
                ),
                AnimatedBuilder(
                  animation: _celebCtl,
                  builder: (_, __) {
                    if (_celebCtl.value <= 0 || _celebCtl.value >= 1) return const SizedBox.shrink();
                    return Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 12),
                        decoration: panelDeco(radius: 16, border: _celebColor),
                        child: Text(_celebText, style: ts(32, color: _celebColor, w: FontWeight.w900, ls: 2)),
                      ),
                    );
                  },
                ),
                Positioned(
                  left: 8,
                  right: 8,
                  bottom: 6,
                  child: _mode == AppMode.match
                      ? Container(
                          height: 62,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          decoration: panelDeco(),
                          child: Row(
                            children: <Widget>[
                              Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text('$_teamName $_teamRuns/$_teamWkts', style: ts(20, w: FontWeight.w900)),
                                  Text('OVERS ${_legalBalls ~/ 6}.${_legalBalls % 6}', style: ts(9.5, color: Pal.cyan)),
                                ],
                              ),
                              const SizedBox(width: 16),
                              Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text('${st.name}* ${st.runs}(${st.balls})  SR ${st.sr.toStringAsFixed(0)}',
                                      style: ts(11, color: Pal.amber, w: FontWeight.w800)),
                                  Text('${ns.name} ${ns.runs}(${ns.balls})  SR ${ns.sr.toStringAsFixed(0)}',
                                      style: ts(10.5)),
                                ],
                              ),
                              const SizedBox(width: 16),
                              Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text('${bw.name} ${bw.wickets}-${bw.runs} (${bw.overs})', style: ts(11, w: FontWeight.w800)),
                                  Text('ECO ${bw.eco.toStringAsFixed(2)}', style: ts(9.5, color: Pal.green)),
                                ],
                              ),
                              const Spacer(),
                              Row(
                                children: _over.reversed.take(6).toList().reversed.map((BallDot b) {
                                  return Container(
                                    margin: const EdgeInsets.symmetric(horizontal: 2),
                                    width: 22,
                                    height: 22,
                                    decoration: BoxDecoration(color: b.color, shape: BoxShape.circle),
                                    alignment: Alignment.center,
                                    child: Text(b.label, style: ts(10, w: FontWeight.w900)),
                                  );
                                }).toList(),
                              ),
                            ],
                          ),
                        )
                      : Container(
                          padding: const EdgeInsets.all(10),
                          decoration: panelDeco(border: Pal.green),
                          child: Text(
                            d == null
                                ? 'AI COACH: Point camera at pitch & bowl a ball (or tap TEST BALL).'
                                : 'AI COACH (${d.coach}/100): ${d.tip}',
                            style: ts(12, color: Pal.green),
                          ),
                        ),
                ),
                Positioned(
                  left: 8,
                  right: 8,
                  bottom: 6,
                  child: _mode == AppMode.match
                      ? Container(
                          height: 62,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          decoration: panelDeco(),
                          child: Row(
                            children: <Widget>[
                              Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text('$_teamName $_teamRuns/$_teamWkts', style: ts(20, w: FontWeight.w900)),
                                  Text('OVERS ${_legalBalls ~/ 6}.${_legalBalls % 6}', style: ts(9.5, color: Pal.cyan)),
                                ],
                              ),
                              const SizedBox(width: 16),
                              Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text('${st.name}* ${st.runs}(${st.balls})  SR ${st.sr.toStringAsFixed(0)}',
                                      style: ts(11, color: Pal.amber, w: FontWeight.w800)),
                                  Text('${ns.name} ${ns.runs}(${ns.balls})  SR ${ns.sr.toStringAsFixed(0)}',
                                      style: ts(10.5)),
                                ],
                              ),
                              const SizedBox(width: 16),
                              Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text('${bw.name} ${bw.wickets}-${bw.runs} (${bw.overs})', style: ts(11, w: FontWeight.w800)),
                                  Text('ECO ${bw.eco.toStringAsFixed(2)}', style: ts(9.5, color: Pal.green)),
                                ],
                              ),
                              const Spacer(),
                              Row(
                                children: _over.reversed.take(6).toList().reversed.map((BallDot b) {
                                  return Container(
                                    margin: const EdgeInsets.symmetric(horizontal: 2),
                                    width: 22,
                                    height: 22,
                                    decoration: BoxDecoration(color: b.color, shape: BoxShape.circle),
                                    alignment: Alignment.center,
                                    child: Text(b.label, style: ts(10, w: FontWeight.w900)),
                                  );
                                }).toList(),
                              ),
                            ],
                          ),
                        )
                      : Container(
                          padding: const EdgeInsets.all(10),
                          decoration: panelDeco(border: Pal.green),
                          child: Text(
                            d == null
                                ? 'AI COACH: Point camera at pitch & bowl a ball (or tap TEST BALL).'
                                : 'AI COACH (${d.coach}/100): ${d.tip}',
                            style: ts(12, color: Pal.green),
                          ),
                        ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
  Widget _modeChip(String label, AppMode m) {
    final bool sel = _mode == m;
    return GestureDetector(
      onTap: () => setState(() => _mode = m),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(color: sel ? Pal.cyan : Colors.transparent, borderRadius: BorderRadius.circular(14)),
        child: Text(label, style: ts(9.5, color: sel ? Colors.black : Pal.ink, w: FontWeight.w800)),
      ),
    );
  }

  Widget _btn(String label, Color col, VoidCallback onTap) => Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: SizedBox(
          width: double.infinity,
          height: 32,
          child: ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: tint(col, 0.28), padding: EdgeInsets.zero),
            onPressed: onTap,
            child: Text(label, style: ts(10, color: col, w: FontWeight.w900)),
          ),
        ),
      );

  Widget _qBtn(String label, Color col, VoidCallback onTap) => Expanded(
        child: Padding(
          padding: const EdgeInsets.all(2),
          child: SizedBox(
            height: 34,
            child: ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: tint(col, 0.28), padding: EdgeInsets.zero),
              onPressed: onTap,
              child: Text(label, style: ts(12, color: col, w: FontWeight.w900)),
            ),
          ),
        ),
      );
}

class SnickoPainter extends CustomPainter {
  final bool hasEdge;
  final int seed;
  SnickoPainter({required this.hasEdge, required this.seed});

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xFF040A14));
    final Random rnd = Random(seed);
    final Path p = Path()..moveTo(0, size.height * 0.5);
    for (int i = 0; i <= 80; i++) {
      final double x = (i / 80) * size.width;
      double amp = 3.0 + rnd.nextDouble() * 4.0;
      if (hasEdge && (i - 40).abs() <= 2) amp = size.height * 0.44;
      p.lineTo(x, size.height * 0.5 + (i.isEven ? -amp : amp));
    }
    canvas.drawPath(
      p,
      Paint()
        ..color = hasEdge ? Pal.amber : Pal.green
        ..strokeWidth = 2
        ..style = PaintingStyle.stroke,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}

class TracerPainter extends CustomPainter {
  final Delivery? d;
  final TrajectoryPath? path;
  final ViewAngle view;
  final Animation<double> anim;

  TracerPainter({required this.d, required this.path, required this.view, required this.anim}) : super(repaint: anim);

  @override
  void paint(Canvas canvas, Size size) {
    final CameraRig rig = CameraRig.of(view);
    final List<Vec3> c = <Vec3>[
      const Vec3(-1.52, 0, -0.3),
      const Vec3(1.52, 0, -0.3),
      const Vec3(1.52, 0, 20.4),
      const Vec3(-1.52, 0, 20.4),
    ];
    final List<Projected?> pc = c.map((Vec3 v) => rig.project(v, size)).toList();
    if (!pc.contains(null)) {
      final Path poly = Path()
        ..moveTo(pc[0]!.o.dx, pc[0]!.o.dy)
        ..lineTo(pc[1]!.o.dx, pc[1]!.o.dy)
        ..lineTo(pc[2]!.o.dx, pc[2]!.o.dy)
        ..lineTo(pc[3]!.o.dx, pc[3]!.o.dy)
        ..close();
      canvas.drawPath(poly, Paint()..color = tint(Pal.cyan, 0.08));
      canvas.drawPath(poly, Paint()..color = tint(Pal.cyan, 0.35)..style = PaintingStyle.stroke..strokeWidth = 1.4);
    }

    for (final double sx in <double>[-0.11, 0, 0.11]) {
      final Projected? b = rig.project(Vec3(sx, 0, 0), size);
      final Projected? t = rig.project(Vec3(sx, 0.71, 0), size);
      if (b != null && t != null) {
        canvas.drawLine(b.o, t.o, Paint()..color = (d?.hitsStumps ?? false) ? Pal.red : Colors.white70..strokeWidth = 2.4);
      }
    }

    final TrajectoryPath? tp = path;
    if (d == null || tp == null) return;
    final int count = max(2, (tp.pts.length * anim.value).round());
    final Path curve = Path();
    bool started = false;
    Offset? bounceO;
    Offset? headO;

    for (int i = 0; i < count && i < tp.pts.length; i++) {
      final Projected? pr = rig.project(tp.pts[i], size);
      if (pr == null) continue;
      if (!started) {
        curve.moveTo(pr.o.dx, pr.o.dy);
        started = true;
      } else {
        curve.lineTo(pr.o.dx, pr.o.dy);
      }
      if (i == tp.bounceIndex) bounceO = pr.o;
      headO = pr.o;
    }

    if (started) {
      canvas.drawPath(curve, Paint()..color = tint(Pal.cyan, 0.38)..strokeWidth = 8..style = PaintingStyle.stroke);
      canvas.drawPath(curve, Paint()..color = Pal.amber..strokeWidth = 3..style = PaintingStyle.stroke);
    }
    if (bounceO != null) {
      canvas.drawCircle(bounceO, 6, Paint()..color = Pal.red);
      drawText(canvas, d!.length.label, bounceO.translate(8, -6), color: Pal.amber, size: 9.5);
    }
    if (headO != null) {
      canvas.drawCircle(headO, 5, Paint()..color = Colors.white);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}
