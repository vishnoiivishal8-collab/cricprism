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

TextStyle ts(double size, {Color color = Pal.ink, FontWeight w = FontWeight.w600, double ls = 0.3}) =>
    TextStyle(color: color, fontSize: size, fontWeight: w, letterSpacing: ls, height: 1.1);

BoxDecoration panelDeco({double radius = 12, Color? border}) => BoxDecoration(
      color: Pal.panel,
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(color: border ?? tint(Pal.cyan, 0.28)),
    );

void drawText(Canvas c, String s, Offset o, {Color color = Colors.white, double size = 11, FontWeight weight = FontWeight.w700}) {
  final TextPainter tp = TextPainter(
    text: TextSpan(text: s, style: TextStyle(color: color, fontSize: size, fontWeight: weight)),
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: 400);
  tp.paint(c, o);
}

enum AppMode { match, practice }
enum ViewAngle { frontOn, stumpCam, sideOn, aerial }
extension ViewAngleX on ViewAngle {
  String get shortLabel => ['FRONT-ON', 'STUMP CAM', 'SIDE-ON', 'AERIAL'][index];
}

enum BallWear { brandNew, semiWorn, reverse, deteriorated }
extension BallWearX on BallWear {
  String get label => ['Brand New', 'Semi-Worn', 'Reverse Swing', 'Deteriorated'][index];
}

enum PitchCond { greenSeamer, hardBouncy, dryDusty, cracked }
enum PitchLength { yorker, full, good, shortPitch, bouncer }
extension PitchLengthX on PitchLength {
  String get label => ['YORKER', 'FULL LENGTH', 'GOOD LENGTH', 'SHORT PITCH', 'BOUNCER'][index];
  String get speech => ['Yorker', 'Full length', 'Good length', 'Short pitch', 'Bouncer'][index];
}

enum LineCorridor { outsideOff, stumps, downLeg }
extension LineCorridorX on LineCorridor {
  String get label => ['OUTSIDE OFF', 'STUMPS', 'DOWN LEG'][index];
  String get speech => ['Outside off', 'On the stumps', 'Down the leg side'][index];
}

enum Light { green, amber, red }

class Vec3 {
  final double x, y, z;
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
  final Vec3 pos, target, up;
  final double vfov, gain;
  const CameraRig({required this.pos, required this.target, required this.up, required this.vfov, required this.gain});

  static CameraRig of(ViewAngle v) => switch (v) {
        ViewAngle.frontOn => const CameraRig(pos: Vec3(0, 4.4, 27), target: Vec3(0, 0, 4), up: Vec3(0, 1, 0), vfov: 56, gain: 2.0),
        ViewAngle.stumpCam => const CameraRig(pos: Vec3(0, 0.75, -2.2), target: Vec3(0, 1.2, 12), up: Vec3(0, 1, 0), vfov: 50, gain: 1.6),
        ViewAngle.sideOn => const CameraRig(pos: Vec3(26, 1.8, 10), target: Vec3(0, 1.8, 10), up: Vec3(0, 1, 0), vfov: 27, gain: 1.0),
        ViewAngle.aerial => const CameraRig(pos: Vec3(0, 34, 10), target: Vec3(0, 0, 10), up: Vec3(-1, 0, 0), vfov: 21, gain: 3.0),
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
    return Projected(Offset(size.width * 0.5 + d.dot(r) / zc * focal, size.height * 0.5 - d.dot(u) / zc * focal), focal / zc);
  }
}

class BallOutcome {
  final int runs;
  final bool wicket;
  const BallOutcome({this.runs = 0, this.wicket = false});
  static const BallOutcome wicketBall = BallOutcome(wicket: true);
}

class Delivery {
  final int id;
  final double releaseSpeed, pitchSpeed, bounceZ, bounceX, releaseX, releaseY, swingDeg, swingM, swingExp, seamMm, seamM, slopeM, finalX, finalY, impactX;
  final PitchLength length;
  final LineCorridor line;
  final bool hitsStumps, hasEdge, isOpticalLive;
  final int coach;
  final String tip, wicketKind;
  String outcome = '-';

  Delivery({
    required this.id, required this.releaseSpeed, required this.pitchSpeed, required this.length, required this.line,
    required this.bounceZ, required this.bounceX, required this.releaseX, required this.releaseY, required this.swingDeg,
    required this.swingM, required this.swingExp, required this.seamMm, required this.seamM, required this.slopeM,
    required this.finalX, required this.finalY, required this.impactX, required this.hitsStumps, required this.coach,
    required this.tip, required this.hasEdge, required this.wicketKind, this.isOpticalLive = false,
  });

  String get swingLabel => '${swingDeg.abs().toStringAsFixed(1)}° ${swingDeg >= 0 ? 'AWAY' : 'IN'}';
}

class PhysicsEngine {
  static Delivery generate({required Random rnd, required int id, required BallWear wear, required PitchCond pitch, required double target, double? optSpeed, double? optX, BallOutcome? outcome}) {
    final double speed = optSpeed != null ? (clampD(optSpeed, 60, 158) * 10).round() / 10 : (clampD(target + (rnd.nextDouble() - 0.5) * 16, 115, 152) * 10).round() / 10;
    final double pitchSpeed = speed * 0.91;
    String kind = '';
    bool biasStumps = false;
    if (outcome != null && outcome.wicket) {
      kind = rnd.nextBool() ? 'BOWLED' : 'LBW';
      biasStumps = true;
    }
    final double zb = biasStumps ? (1.0 + rnd.nextDouble() * 4.0) : (0.8 + rnd.nextDouble() * 8.5);
    final PitchLength len = zb < 2.0 ? PitchLength.yorker : (zb < 4.0 ? PitchLength.full : (zb < 6.0 ? PitchLength.good : (zb < 8.0 ? PitchLength.shortPitch : PitchLength.bouncer)));
    final double xr = -0.1 + rnd.nextDouble() * 0.4;
    final double yr = 2.05;
    final double xb = optX != null ? clampD(optX, -0.8, 0.9) : (biasStumps ? 0.02 : clampD((rnd.nextDouble() - 0.45) * 0.9, -0.8, 0.9));
    final LineCorridor line = xb > 0.15 ? LineCorridor.outsideOff : (xb < -0.15 ? LineCorridor.downLeg : LineCorridor.stumps);
    final double swingDeg = (rnd.nextBool() ? 1.0 : -1.0) * (wear == BallWear.reverse ? 3.1 : 1.8);
    final double swingM = (19.1 - zb) * tan(swingDeg * pi / 180.0) * 0.5;
    final double seamMm = 18.0 * (rnd.nextBool() ? 1.0 : -1.0);
    final double seamM = seamMm / 1000.0 * 2.2;
    final double slopeM = clampD((xb - xr) / (19.1 - zb) * zb * 0.9, -0.6, 0.6);
    final double finalY = biasStumps ? 0.38 : clampD(0.08 + zb * 0.105, 0.05, 2.0);
    final double finalX = biasStumps ? 0.01 : (xb + slopeM + seamM);
    final bool hits = finalX.abs() <= 0.1143 && finalY <= 0.711;
    final int coach = clampI((100 - (speed - target).abs() * 1.4 - (xb - 0.1).abs() * 30).round(), 45, 99);
    return Delivery(
      id: id, releaseSpeed: speed, pitchSpeed: pitchSpeed, length: len, line: line, bounceZ: zb, bounceX: xb,
      releaseX: xr, releaseY: yr, swingDeg: swingDeg, swingM: swingM, swingExp: 2.0, seamMm: seamMm, seamM: seamM,
      slopeM: slopeM, finalX: finalX, finalY: finalY, impactX: xb, hitsStumps: hits, coach: coach,
      tip: coach >= 85 ? 'Elite line and length — great wrist position.' : 'Focus on hitting top of off-stump.',
      hasEdge: rnd.nextDouble() < 0.12, wicketKind: kind, isOpticalLive: optSpeed != null,
    );
  }
}

class TrajectoryPath {
  static const int pre = 40, post = 26;
  final List<Vec3> pts;
  const TrajectoryPath(this.pts);
  int get bounceIndex => pre;

  factory TrajectoryPath.build(Delivery d) {
    final List<Vec3> pts = <Vec3>[];
    final double xAim = d.bounceX - d.swingM;
    for (int i = 0; i <= pre; i++) {
      final double s = i / pre;
      pts.add(Vec3(d.releaseX + (xAim - d.releaseX) * s + d.swingM * pow(s, d.swingExp), d.releaseY * (1 - pow(s, 1.7)), 19.1 + (d.bounceZ - 19.1) * s));
    }
    for (int i = 1; i <= post; i++) {
      final double s = i / post;
      pts.add(Vec3(d.bounceX + d.slopeM * s + d.seamM * (1 - (1 - s) * (1 - s)), d.finalY * (1 - pow(1 - s, 1.8)), d.bounceZ * (1 - s)));
    }
    return TrajectoryPath(pts);
  }
}

class DrsResult {
  final Light pitching, impact, wickets;
  final String pitchingText, impactText, wicketsText, verdict, speech;
  final Color verdictColor;
  const DrsResult({required this.pitching, required this.impact, required this.wickets, required this.pitchingText, required this.impactText, required this.wicketsText, required this.verdict, required this.verdictColor, required this.speech});
}

class DrsEngine {
  static DrsResult evaluate(Delivery d) {
    final Light pL = d.bounceX < -0.14 ? Light.red : Light.green;
    final Light iL = d.impactX.abs() <= 0.13 ? Light.green : Light.red;
    final Light wL = d.hitsStumps ? Light.green : Light.red;
    final bool isOut = !d.hasEdge && pL == Light.green && iL == Light.green && wL == Light.green;
    final String verdict = d.hasEdge ? 'NOT OUT · BAT EDGE' : (isOut ? 'OUT · LBW' : 'NOT OUT');
    return DrsResult(
      pitching: pL, impact: iL, wickets: wL,
      pitchingText: pL == Light.green ? 'IN LINE' : 'OUTSIDE LEG',
      impactText: iL == Light.green ? 'IN LINE' : 'OUTSIDE',
      wicketsText: wL == Light.green ? 'HITTING' : 'MISSING',
      verdict: verdict, verdictColor: isOut ? Pal.red : Pal.green,
      speech: 'DRS Review. Decision: $verdict.',
    );
  }
}

class Batter {
  String name;
  int runs = 0, balls = 0, fours = 0, sixes = 0;
  Batter(this.name);
  double get sr => balls == 0 ? 0.0 : runs * 100.0 / balls;
}

class Bowler {
  String name;
  int legalBalls = 0, runs = 0, wickets = 0;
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
  final String name, phone, gmail;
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
          : CricPrismHome(user: _user!, onLogout: () => setState(() => _user = null)),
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
  String? _generatedOtp, _errorMsg;

  Future<void> _sendOtp() async {
    if (_phoneCtrl.text.trim().length < 10 || !_gmailCtrl.text.contains('@')) {
      setState(() => _errorMsg = 'Enter valid 10-digit Mobile Number & Gmail ID.');
      return;
    }
    final String code = (1000 + Random().nextInt(9000)).toString();
    setState(() {
      _generatedOtp = code;
      _errorMsg = null;
    });
    try {
      await _tts.speak('Your CricPrism O T P is $code');
    } catch (_) {}
  }

  void _verifyOtp() {
    if (_generatedOtp != null && _otpCtrl.text.trim() == _generatedOtp) {
      widget.onVerified(UserProfile(
        name: _nameCtrl.text.trim().isEmpty ? 'Vishal' : _nameCtrl.text.trim(),
        phone: '+91 ${_phoneCtrl.text.trim()}',
        gmail: _gmailCtrl.text.trim(),
      ));
    } else {
      setState(() => _errorMsg = 'Invalid OTP. Check the 4-digit code.');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF040912),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Container(
            width: 520,
            padding: const EdgeInsets.all(18),
            decoration: panelDeco(radius: 18, border: Pal.cyan),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text('CRICPRISM · ATHLETE LOGIN', style: ts(16, color: Pal.cyan, w: FontWeight.w900, ls: 1.5)),
                const SizedBox(height: 12),
                Row(
                  children: <Widget>[
                    Expanded(child: TextField(controller: _nameCtrl, decoration: const InputDecoration(labelText: 'Player Name', isDense: true))),
                    const SizedBox(width: 10),
                    Expanded(child: TextField(controller: _phoneCtrl, keyboardType: TextInputType.phone, maxLength: 10, decoration: const InputDecoration(labelText: 'Mobile (+91)', counterText: '', isDense: true))),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: <Widget>[
                    Expanded(child: TextField(controller: _gmailCtrl, keyboardType: TextInputType.emailAddress, decoration: const InputDecoration(labelText: 'Gmail ID', isDense: true))),
                    const SizedBox(width: 10),
                    ElevatedButton(style: ElevatedButton.styleFrom(backgroundColor: Pal.cyan, foregroundColor: Colors.black), onPressed: _sendOtp, child: const Text('SEND OTP')),
                  ],
                ),
                if (_generatedOtp != null) ...<Widget>[
                  const SizedBox(height: 10),
                  Text('OTP CODE: $_generatedOtp', style: ts(13, color: Pal.green, w: FontWeight.w900, ls: 2)),
                  const SizedBox(height: 8),
                  Row(
                    children: <Widget>[
                      Expanded(child: TextField(controller: _otpCtrl, keyboardType: TextInputType.number, maxLength: 4, decoration: const InputDecoration(labelText: 'Enter 4-Digit OTP', counterText: '', isDense: true))),
                      const SizedBox(width: 12),
                      ElevatedButton(style: ElevatedButton.styleFrom(backgroundColor: Pal.green, foregroundColor: Colors.black), onPressed: _verifyOtp, child: const Text('VERIFY & ENTER')),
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

  Widget _btn(String label, Color col, VoidCallback onTap) => Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: SizedBox(width: double.infinity, height: 32, child: ElevatedButton(style: ElevatedButton.styleFrom(backgroundColor: tint(col, 0.28), padding: EdgeInsets.zero), onPressed: onTap, child: Text(label, style: ts(10, color: col, w: FontWeight.w900)))),
      );

  Widget _qBtn(String label, Color col, VoidCallback onTap) => Expanded(
        child: Padding(padding: const EdgeInsets.all(2), child: SizedBox(height: 34, child: ElevatedButton(style: ElevatedButton.styleFrom(backgroundColor: tint(col, 0.28), padding: EdgeInsets.zero), onPressed: onTap, child: Text(label, style: ts(12, color: col, w: FontWeight.w900))))),
      );

class TracerPainter extends CustomPainter {
  final Delivery? d;
  final TrajectoryPath? path;
  final ViewAngle view;
  final Animation<double> anim;
  TracerPainter({required this.d, required this.path, required this.view, required this.anim}) : super(repaint: anim);

  @override
  void paint(Canvas canvas, Size size) {
    final CameraRig rig = CameraRig.of(view);
    for (final double sx in <double>[-0.11, 0, 0.11]) {
      final Projected? b = rig.project(Vec3(sx, 0, 0), size);
      final Projected? t = rig.project(Vec3(sx, 0.71, 0), size);
      if (b != null && t != null) canvas.drawLine(b.o, t.o, (Paint()..color = (d?.hitsStumps ?? false) ? Pal.red : Colors.white70)..strokeWidth = 2.4);
    }
    if (d == null || path == null) return;
    final int count = max(2, (path!.pts.length * anim.value).round());
    final Path curve = Path();
    bool started = false;
    Offset? headO;
    for (int i = 0; i < count && i < path!.pts.length; i++) {
      final Projected? pr = rig.project(path!.pts[i], size);
      if (pr == null) continue;
      if (!started) { curve.moveTo(pr.o.dx, pr.o.dy); started = true; } else { curve.lineTo(pr.o.dx, pr.o.dy); }
      headO = pr.o;
    }
    if (started) canvas.drawPath(curve, Paint()..color = Pal.amber..strokeWidth = 3..style = PaintingStyle.stroke);
    if (headO != null) canvas.drawCircle(headO, 5, Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}
