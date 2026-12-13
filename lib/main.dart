import 'dart:async';
import 'dart:math';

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
  static const BallOutcome wideBall = BallOutcome(wide: true);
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
    BallOutcome? outcome,
  }) {
    double gauss() => (rnd.nextDouble() + rnd.nextDouble() + rnd.nextDouble() - 1.5) / 1.5;
    final double speed = (clampD(target + gauss() * 9, 115, 152) * 10).round() / 10;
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
    final double xb = biasStumps
        ? clampD(gauss() * 0.08, -0.11, 0.11)
        : clampD(0.10 + gauss() * 0.38, -0.85, 0.95);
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
  final String name;
  int runs = 0;
  int balls = 0;
  int fours = 0;
  int sixes = 0;
  Batter(this.name);
  double get sr => balls == 0 ? 0.0 : runs * 100.0 / balls;
}

class Bowler {
  final String name;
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
class CricPrismApp extends StatelessWidget {
  const CricPrismApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'CricPrism',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(scaffoldBackgroundColor: Colors.black),
      home: const CricPrismHome(),
    );
  }
}

class CricPrismHome extends StatefulWidget {
  const CricPrismHome({super.key});

  @override
  State<CricPrismHome> createState() => _CricPrismHomeState();
}

class _CricPrismHomeState extends State<CricPrismHome> with TickerProviderStateMixin {
  final Random _rnd = Random();
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  CameraController? _cam;
  bool _camReady = false;
  late final AnimationController _traceCtl;
  late final AnimationController _celebCtl;

  AppMode _mode = AppMode.match;
  ViewAngle _view = ViewAngle.frontOn;
  BallWear _wear = BallWear.brandNew;
  PitchCond _pitch = PitchCond.greenSeamer;

  final double _targetSpeed = 138;
  double _topSpeed = 0;
  int _scoreSum = 0;
  int _sessionCount = 0;

  Delivery? _cur;
  TrajectoryPath? _path;
  final List<Delivery> _history = <Delivery>[];
  int _deliverySeq = 0;

  late List<Batter> _batters;
  late List<Bowler> _bowlers;
  int _striker = 0;
  int _nonStriker = 1;
  int _nextIn = 2;
  int _teamRuns = 0;
  int _teamWkts = 0;
  int _legalBalls = 0;
  int _bowlerIdx = 0;
  final List<BallDot> _over = <BallDot>[];

  bool _auto = false;
  Timer? _autoTimer;
  FlutterTts? _tts;
  bool _voiceOn = true;
  String _celebText = '';
  Color _celebColor = Pal.green;

  @override
  void initState() {
    super.initState();
    _traceCtl = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400));
    _celebCtl = AnimationController(vsync: this, duration: const Duration(milliseconds: 2000));
    _resetInnings();
    _initCamera();
    _initTts();
  }

  @override
  void dispose() {
    _autoTimer?.cancel();
    _traceCtl.dispose();
    _celebCtl.dispose();
    _cam?.dispose();
    _tts?.stop();
    super.dispose();
  }

  Future<void> _initCamera() async {
    if (gCameras.isEmpty) return;
    try {
      final CameraController ctl = CameraController(gCameras.first, ResolutionPreset.medium, enableAudio: false);
      await ctl.initialize();
      if (!mounted) return;
      _cam = ctl;
      setState(() => _camReady = true);
    } catch (_) {}
  }

  Future<void> _initTts() async {
    try {
      final FlutterTts t = FlutterTts();
      await t.setLanguage('en-US');
      await t.setSpeechRate(0.52);
      _tts = t;
    } catch (_) {}
  }

  Future<void> _say(String txt) async {
    if (!_voiceOn || _tts == null) return;
    try {
      await _tts!.stop();
      await _tts!.speak(txt);
    } catch (_) {}
  }

  void _resetInnings() {
    _batters = <String>['A. Kapoor', 'V. Rana', 'S. Iyer', 'K. Dev', 'R. Nair', 'M. Singh', 'D. Patel', 'H. Verma', 'T. Joshi', 'N. Rao', 'P. Das']
        .map((String n) => Batter(n))
        .toList();
    _bowlers = <String>['J. Malik', 'S. Khan', 'O. Brooks', 'L. Dunn'].map((String n) => Bowler(n)).toList();
    _striker = 0;
    _nonStriker = 1;
    _nextIn = 2;
    _teamRuns = 0;
    _teamWkts = 0;
    _legalBalls = 0;
    _bowlerIdx = 0;
    _over.clear();
  }

  void _bowl(BallOutcome? o) {
    if (_teamWkts >= 10) _resetInnings();
    final bool scoring = _mode == AppMode.match;
    final BallOutcome? out = scoring ? (o ?? const BallOutcome(runs: 0)) : null;
    _deliverySeq += 1;

    final Delivery d = PhysicsEngine.generate(
      rnd: _rnd,
      id: _deliverySeq,
      wear: _wear,
      pitch: _pitch,
      target: _targetSpeed,
      outcome: out,
    );

    final StringBuffer sp = StringBuffer(
        '${d.releaseSpeed.round()} kilometers per hour. ${d.length.speech}. ${d.line.speech}. ');

    if (out != null) {
      if (_legalBalls > 0 && _legalBalls % 6 == 0 && _over.length >= 6) {
        _over.clear();
        _bowlerIdx = (_bowlerIdx + 1) % _bowlers.length;
      }
      final Bowler b = _bowlers[_bowlerIdx];
      final Batter st = _batters[_striker];
      st.balls += 1;
      b.legalBalls += 1;
      _legalBalls += 1;

      if (out.wicket) {
        _teamWkts += 1;
        b.wickets += 1;
        d.outcome = 'W';
        _over.add(const BallDot('W', Pal.red));
        _celebText = 'WICKET!';
        _celebColor = Pal.red;
        _celebCtl.forward(from: 0);
        sp.write('Wicket! ${d.wicketKind}. ');
        if (_teamWkts < 10 && _nextIn < _batters.length) {
          _striker = _nextIn++;
        }
      } else {
        st.runs += out.runs;
        b.runs += out.runs;
        _teamRuns += out.runs;
        d.outcome = '${out.runs}';
        _over.add(BallDot('${out.runs}', out.runs == 4 ? Pal.green : (out.runs == 6 ? Pal.purple : Pal.cyan)));
        if (out.runs == 4) {
          st.fours += 1;
          _celebText = 'FOUR!';
          _celebColor = Pal.green;
          _celebCtl.forward(from: 0);
          sp.write('Boundary four! ');
        } else if (out.runs == 6) {
          st.sixes += 1;
          _celebText = 'SIX! ${72 + _rnd.nextInt(38)}M';
          _celebColor = Pal.purple;
          _celebCtl.forward(from: 0);
          sp.write('Massive six! ');
        }
        if (out.runs.isOdd) {
          final int tmp = _striker;
          _striker = _nonStriker;
          _nonStriker = tmp;
        }
      }
      if (_legalBalls % 6 == 0) {
        final int tmp = _striker;
        _striker = _nonStriker;
        _nonStriker = tmp;
        sp.write('End of over. Strike rotated.');
      }
    } else {
      d.outcome = d.hitsStumps ? 'STUMPS' : 'NETS';
      sp.write('Coach score ${d.coach}.');
    }

    _history.insert(0, d);
    _sessionCount += 1;
    _scoreSum += d.coach;
    if (d.releaseSpeed > _topSpeed) _topSpeed = d.releaseSpeed;

    setState(() {
      _cur = d;
      _path = TrajectoryPath.build(d);
    });
    _traceCtl.forward(from: 0);
    _say(sp.toString());
  }

  void _toggleAuto() {
    setState(() => _auto = !_auto);
    _autoTimer?.cancel();
    if (_auto) {
      _autoTimer = Timer.periodic(const Duration(seconds: 5), (_) {
        if (!mounted) return;
        final List<int> r = <int>[0, 1, 2, 4, 6];
        _bowl(_rnd.nextDouble() < 0.14 ? BallOutcome.wicketBall : BallOutcome(runs: r[_rnd.nextInt(r.length)]));
      });
    }
  }
  void _openDrs() {
    final Delivery? d = _cur;
    if (d == null) return;
    final DrsResult res = DrsEngine.evaluate(d);
    _say(res.speech);
    showDialog<void>(
      context: context,
      barrierColor: Colors.black87,
      builder: (_) => Dialog(
        backgroundColor: const Color(0xF2060D18),
        child: Container(
          width: 480,
          padding: const EdgeInsets.all(14),
          decoration: panelDeco(border: res.verdictColor),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: <Widget>[
                  Text('AI UMPIRE · DRS & ULTRAEDGE', style: ts(13, color: Pal.cyan, w: FontWeight.w900)),
                  IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
                ],
              ),
              SizedBox(
                height: 55,
                width: double.infinity,
                child: CustomPaint(painter: SnickoPainter(hasEdge: d.hasEdge, seed: d.id * 97)),
              ),
              const SizedBox(height: 10),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: <Widget>[
                  _drsPill('PITCHING', res.pitchingText, res.pitching == Light.green ? Pal.green : Pal.red),
                  _drsPill('IMPACT', res.impactText, res.impact == Light.green ? Pal.green : Pal.red),
                  _drsPill('WICKETS', res.wicketsText, res.wickets == Light.green ? Pal.green : Pal.red),
                ],
              ),
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 10),
                decoration: BoxDecoration(color: res.verdictColor, borderRadius: BorderRadius.circular(8)),
                alignment: Alignment.center,
                child: Text('DECISION: ${res.verdict}', style: ts(14, color: Colors.black, w: FontWeight.w900)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _drsPill(String k, String v, Color c) => Container(
        width: 135,
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(color: tint(c, 0.18), borderRadius: BorderRadius.circular(8), border: Border.all(color: c)),
        child: Column(children: <Widget>[
          Text(k, style: ts(8, color: Pal.dim)),
          const SizedBox(height: 3),
          Text(v, style: ts(10, color: c, w: FontWeight.w900)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final Delivery? d = _cur;
    final Batter st = _batters[_striker];
    final Batter ns = _batters[_nonStriker];
    final Bowler bw = _bowlers[_bowlerIdx];

    return Scaffold(
      key: _scaffoldKey,
      drawer: Drawer(
        width: 320,
        backgroundColor: const Color(0xF2070E19),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text('ATHLETE ANALYTICS & LOGS', style: ts(14, color: Pal.cyan, w: FontWeight.w900)),
                const SizedBox(height: 8),
                Text('Top Speed: ${_topSpeed.toStringAsFixed(1)} km/h  |  Avg Coach: ${_sessionCount == 0 ? 0 : (_scoreSum ~/ _sessionCount)}/100',
                    style: ts(11, color: Pal.amber)),
                const Divider(color: Colors.white24),
                Expanded(
                  child: ListView.builder(
                    itemCount: _history.length,
                    itemBuilder: (_, int i) {
                      final Delivery x = _history[i];
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Text('#${x.id} • ${x.releaseSpeed.toStringAsFixed(1)} km/h • ${x.length.label} • Coach ${x.coach}',
                            style: ts(11)),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      body: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          if (_camReady && _cam != null)
            FittedBox(
              fit: BoxFit.cover,
              child: SizedBox(
                width: _cam!.value.previewSize?.height ?? 1280,
                height: _cam!.value.previewSize?.width ?? 720,
                child: CameraPreview(_cam!),
              ),
            )
          else
            Container(color: const Color(0xFF06150E)),
          CustomPaint(painter: TracerPainter(d: _cur, path: _path, view: _view, anim: _traceCtl)),
          SafeArea(
            child: Stack(
              children: <Widget>[
                Positioned(
                  top: 6,
                  left: 8,
                  right: 8,
                  child: Container(
                    height: 42,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    decoration: panelDeco(radius: 12),
                    child: Row(
                      children: <Widget>[
                        InkWell(
                          onTap: () => _scaffoldKey.currentState?.openDrawer(),
                          child: const Icon(Icons.account_circle, color: Pal.cyan, size: 24),
                        ),
                        const SizedBox(width: 8),
                        Text('CRICPRISM', style: ts(13, w: FontWeight.w900, ls: 1.4)),
                        const SizedBox(width: 10),
                        InkWell(
                          onTap: () => setState(() => _view = ViewAngle.values[(_view.index + 1) % ViewAngle.values.length]),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            decoration: panelDeco(radius: 14, border: Pal.amber),
                            child: Text('🎥 ${_view.shortLabel}', style: ts(9.5, color: Pal.amber)),
                          ),
                        ),
                        const SizedBox(width: 6),
                        InkWell(
                          onTap: () => setState(() => _wear = BallWear.values[(_wear.index + 1) % BallWear.values.length]),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            decoration: panelDeco(radius: 14),
                            child: Text('⚾ ${_wear.label.toUpperCase()}', style: ts(9.5, color: Pal.cyan)),
                          ),
                        ),
                        const Spacer(),
                        IconButton(
                          icon: Icon(_voiceOn ? Icons.volume_up : Icons.volume_off, size: 18, color: Pal.cyan),
                          onPressed: () => setState(() => _voiceOn = !_voiceOn),
                        ),
                        _modeChip('MATCH', AppMode.match),
                        const SizedBox(width: 4),
                        _modeChip('PRACTICE', AppMode.practice),
                      ],
                    ),
                  ),
                ),
                Positioned(
                  top: 54,
                  left: 8,
                  child: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: panelDeco(),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(d == null ? '-- KM/H' : '${d.releaseSpeed.toStringAsFixed(1)} KM/H',
                            style: ts(20, color: Pal.cyan, w: FontWeight.w900)),
                        const SizedBox(height: 4),
                        Text('PITCH: ${d == null ? '--' : '${d.pitchSpeed.round()} km/h'}', style: ts(10)),
                        Text('LENGTH: ${d?.length.label ?? '--'}', style: ts(10, color: Pal.amber)),
                        Text('LINE: ${d?.line.label ?? '--'}', style: ts(10)),
                        Text('SWING: ${d?.swingLabel ?? '--'}', style: ts(10, color: Pal.purple)),
                        Text('SEAM: ${d?.seamLabel ?? '--'}', style: ts(10)),
                        Text('COACH: ${d == null ? '--' : '${d.coach}/100'}', style: ts(10, color: Pal.green)),
                      ],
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
                        _btn(_auto ? 'AUTO ON' : 'AUTO OFF', _auto ? Pal.green : Pal.dim, _toggleAuto),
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
                          _btn('BOWL', Pal.cyan, () => _bowl(null)),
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
                                  Text('IND $_teamRuns/$_teamWkts', style: ts(20, w: FontWeight.w900)),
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
                            d == null ? 'AI COACH: Tap BOWL to analyse pace, swing & seam.' : 'AI COACH (${d.coach}/100): ${d.tip}',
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
            child: Text(label, style: ts(10.5, color: col, w: FontWeight.w900)),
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
