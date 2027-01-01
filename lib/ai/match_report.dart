import 'dart:math' as math;
import 'package:flutter/material.dart';

class ReportBatter {
  final String name;
  final int runs, balls, fours, sixes;
  final bool out;
  const ReportBatter({required this.name, required this.runs, required this.balls, required this.fours, required this.sixes, required this.out});
  double get sr => balls == 0 ? 0.0 : runs * 100.0 / balls;
}

class ReportBowler {
  final String name;
  final int runs, wickets, legalBalls;
  const ReportBowler({required this.name, required this.runs, required this.wickets, required this.legalBalls});
  String get overs => '${legalBalls ~/ 6}.${legalBalls % 6}';
  double get eco => legalBalls == 0 ? 0.0 : runs * 6.0 / legalBalls;
}

class ReportBall {
  final int runs;
  final String outcome, lengthZone;
  final bool isWicket, isWide, isNoBall;
  final double? pitchNorm, lineNorm, shotAngle, speedKmh;
  const ReportBall({
    required this.runs,
    required this.outcome,
    this.isWicket = false,
    this.isWide = false,
    this.isNoBall = false,
    this.pitchNorm,
    this.lineNorm,
    this.shotAngle,
    this.speedKmh,
    this.lengthZone = '',
  });
}

class AiMatchReportData {
  final String pomName, pomStat, topBatterName, topBatterStat, bestBowlerName, bestBowlerStat;
  final String turningPoint, hinglishSummary;
  final List<String> coachTips;
  final int yorkerCount, fullCount, goodCount, shortCount, trackedPitchBalls, trackedShots;
  final double pomScore, avgSpeed, maxSpeed;
  const AiMatchReportData({
    required this.pomName, required this.pomStat, required this.pomScore,
    required this.topBatterName, required this.topBatterStat,
    required this.bestBowlerName, required this.bestBowlerStat,
    required this.turningPoint, required this.hinglishSummary,
    required this.coachTips,
    required this.yorkerCount, required this.fullCount, required this.goodCount, required this.shortCount,
    required this.avgSpeed, required this.maxSpeed,
    required this.trackedPitchBalls, required this.trackedShots,
  });
}

class AiMatchReportEngine {
  static String classifyZone(ReportBall b) {
    final String z = b.lengthZone.trim().toUpperCase();
    if (z.contains('YORK')) return 'YORKER';
    if (z.contains('FULL')) return 'FULL';
    if (z.contains('GOOD')) return 'GOOD';
    if (z.contains('SHORT') || z.contains('BOUNC')) return 'SHORT';
    final double? p = b.pitchNorm;
    if (p == null) return '';
    if (p <= 0.22) return 'YORKER';
    if (p <= 0.44) return 'FULL';
    if (p <= 0.70) return 'GOOD';
    return 'SHORT';
  }

  static AiMatchReportData generate({
    required String battingTeam, required String bowlingTeam,
    required int teamRuns, required int teamWkts, required int legalBalls, required int extras,
    required bool isSecondInnings, int? target,
    required List<ReportBatter> batters,
    required List<ReportBowler> bowlers,
    required List<ReportBall> balls,
  }) {
    final Map<String, double> impact = <String, double>{};
    final Map<String, String> batStats = <String, String>{};
    final Map<String, String> bowlStats = <String, String>{};

    ReportBatter? topBat;
    for (final ReportBatter b in batters) {
      if (b.runs == 0 && b.balls == 0) continue;
      if (topBat == null || b.runs > topBat.runs || (b.runs == topBat.runs && b.sr > topBat.sr)) topBat = b;
      final double sc = b.runs * 1.5 + b.fours + b.sixes * 2.0 +
          (b.runs >= 30 && b.sr >= 130 ? 8.0 : 0.0) +
          (b.runs >= 50 ? 12.0 : 0.0) + (b.runs >= 100 ? 20.0 : 0.0);
      impact[b.name] = (impact[b.name] ?? 0.0) + sc;
      batStats[b.name] = '${b.runs}${b.out ? '' : '*'} (${b.balls})';
    }

    ReportBowler? bestBowl;
    for (final ReportBowler bw in bowlers) {
      if (bw.legalBalls == 0 && bw.runs == 0 && bw.wickets == 0) continue;
      if (bestBowl == null || bw.wickets > bestBowl.wickets || (bw.wickets == bestBowl.wickets && bw.runs < bestBowl.runs)) bestBowl = bw;
      final double ecoB = (bw.legalBalls >= 6 && bw.eco <= 7.0) ? (7.0 - bw.eco) * 3.0 : 0.0;
      final double sc = bw.wickets * 24.0 + (bw.wickets >= 3 ? 10.0 : 0.0) + (bw.wickets >= 5 ? 18.0 : 0.0) + ecoB;
      impact[bw.name] = (impact[bw.name] ?? 0.0) + sc;
      bowlStats[bw.name] = '${bw.wickets}/${bw.runs} (${bw.overs})';
    }

    String pomName = 'Match in progress';
    double pomScore = 0.0;
    impact.forEach((String k, double v) { if (v > pomScore) { pomScore = v; pomName = k; } });
    String pomStat = 'Abhi data ban raha hai';
    if (pomScore > 0.0) {
      final String? bs = batStats[pomName];
      final String? bws = bowlStats[pomName];
      pomStat = (bs != null && bws != null) ? '$bs & $bws' : (bs ?? bws ?? '');
    }

    int yorker = 0, full = 0, good = 0, short = 0, trackedPitch = 0, trackedShots = 0;
    int dotCount = 0, bigSixes = 0, wicketBalls = 0, shortRuns = 0, fullRuns = 0, yorkerWkts = 0;
    final List<double> speeds = <double>[];

    for (final ReportBall b in balls) {
      final String z = classifyZone(b);
      if (z.isNotEmpty) {
        trackedPitch++;
        if (z == 'YORKER') { yorker++; if (b.isWicket) yorkerWkts++; }
        else if (z == 'FULL') { full++; fullRuns += b.runs; }
        else if (z == 'GOOD') { good++; }
        else if (z == 'SHORT') { short++; shortRuns += b.runs; }
      }
      if (b.shotAngle != null && b.runs > 0) trackedShots++;
      if (!b.isWide && !b.isNoBall && b.runs == 0 && !b.isWicket) dotCount++;
      if (b.speedKmh != null && b.speedKmh! > 40 && b.speedKmh! < 180) speeds.add(b.speedKmh!);
      if (b.runs >= 6) bigSixes++;
      if (b.isWicket) wicketBalls++;
    }

    double avgSpeed = 0.0, maxSpeed = 0.0;
    if (speeds.isNotEmpty) {
      double sum = 0.0;
      for (final double sp in speeds) { sum += sp; if (sp > maxSpeed) maxSpeed = sp; }
      avgSpeed = sum / speeds.length;
    }

    String turn = 'Pehli innings ka base ban raha hai.';
    if (wicketBalls > 0 && bigSixes > 0) { turn = '$wicketBalls wickets aur $bigSixes chhakkon ne momentum palta.'; }
    else if (wicketBalls >= 2) { turn = '$wicketBalls wickets ne batting par pressure banaya.'; }
    else if (bigSixes >= 2) { turn = '$bigSixes chhakkon ne run rate badal diya.'; }
    else if (isSecondInnings && target != null && target > 0) {
      final int need = math.max(0, target - teamRuns);
      turn = need == 0 ? '$battingTeam ne $target ka target chase kar liya!' : 'Chase mein abhi $need runs chahiye.';
    }

    final String ov = '${legalBalls ~/ 6}.${legalBalls % 6}';
    final double rr = legalBalls == 0 ? 0.0 : teamRuns * 6.0 / legalBalls;
    final String summary = (isSecondInnings && target != null && target > 0 && teamRuns >= target)
        ? '$battingTeam ne $teamRuns/$teamWkts ($ov ov) banakar match jeet liya!'
        : (legalBalls == 0 && teamRuns == 0)
            ? 'Match shuru hote hi yahan AI analysis update hoga.'
            : '$battingTeam: $teamRuns/$teamWkts ($ov ov, RR ${rr.toStringAsFixed(2)}, Ext $extras).';

    final List<String> tips = <String>[];
    if (extras >= 4) tips.add('Line control: $extras extras gaye — wide/no-ball rokein.');
    if (trackedPitch >= 4 && yorker == 0) tips.add('Death option: Abhi tak yorker nahi — stumps ki jad mein try karein.');
    else if (yorkerWkts > 0) tips.add('Best weapon: Yorker se $yorkerWkts wicket mile — repeat karein.');
    if (short >= 2 && shortRuns / math.max(1, short) >= 2.5) tips.add('Short ball leak: Short balls par runs ja rahe hain — aage dalein.');
    if (full >= 2 && fullRuns / math.max(1, full) >= 2.5) tips.add('Slot control: Full balls par hit lag raha hai — slower/good length dein.');
    if (speeds.length >= 6) {
      final int half = speeds.length ~/ 2;
      double f = 0.0, s = 0.0;
      for (int i = 0; i < half; i++) { f += speeds[i]; }
      for (int i = half; i < speeds.length; i++) { s += speeds[i]; }
      final double drop = (f / half) - (s / math.max(1, speeds.length - half));
      tips.add(drop >= 5.0
          ? 'Pace drop: ~${drop.toStringAsFixed(1)} km/h gire — rhythm check karein.'
          : 'Consistent pace: Avg ${avgSpeed.toStringAsFixed(1)} km/h steady hai.');
    }
    if (legalBalls >= 6) {
      final int dotPct = (dotCount * 100 / math.max(1, legalBalls)).round();
      tips.add(dotPct >= 40 ? 'Dot pressure badhiya ($dotPct% dots).' : 'Dots $dotPct% — stump line se singles rokein.');
    }
    if (tips.isEmpty) tips.add('Balls track ya score karein — AI Coach tips yahan dikhengi.');

    return AiMatchReportData(
      pomName: pomName, pomStat: pomStat, pomScore: pomScore,
      topBatterName: topBat?.name ?? '-',
      topBatterStat: topBat == null ? '-' : '${topBat.runs}${topBat.out ? '' : '*'} (${topBat.balls}) • SR ${topBat.sr.toStringAsFixed(0)}',
      bestBowlerName: bestBowl?.name ?? '-',
      bestBowlerStat: bestBowl == null ? '-' : '${bestBowl.wickets}/${bestBowl.runs} (${bestBowl.overs}) • Eco ${bestBowl.eco.toStringAsFixed(1)}',
      turningPoint: turn, hinglishSummary: summary, coachTips: tips,
      yorkerCount: yorker, fullCount: full, goodCount: good, shortCount: short,
      avgSpeed: avgSpeed, maxSpeed: maxSpeed, trackedPitchBalls: trackedPitch, trackedShots: trackedShots,
    );
  }
}

class _PitchMapPainter extends CustomPainter {
  final List<ReportBall> balls;
  const _PitchMapPainter(this.balls);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRRect(RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(10)),
        Paint()..color = const Color(0xFF0A1F18));
    final double pw = size.width * 0.62, px = (size.width - pw) / 2, pt = 12, ph = size.height - 24;
    canvas.drawRect(Rect.fromLTWH(px, pt, pw, ph), Paint()..color = const Color(0xFF3A3226));
    canvas.drawRect(Rect.fromLTWH(px, pt, pw, ph),
        Paint()..color = const Color(0x66FFFFFF)..style = PaintingStyle.stroke..strokeWidth = 1);
    final Paint lp = Paint()..color = const Color(0x4438BDF8)..strokeWidth = 0.8;
    for (final double m in <double>[0.22, 0.44, 0.70]) {
      canvas.drawLine(Offset(px, pt + ph * m), Offset(px + pw, pt + ph * m), lp);
    }
    const List<String> lbls = <String>['YORKER', 'FULL', 'GOOD', 'SHORT'];
    const List<double> pos = <double>[0.11, 0.33, 0.57, 0.85];
    for (int i = 0; i < 4; i++) {
      final TextPainter tp = TextPainter(
        text: TextSpan(text: lbls[i], style: const TextStyle(color: Color(0xAA94A3B8), fontSize: 7.5, fontWeight: FontWeight.w700)),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(4, pt + ph * pos[i] - tp.height / 2));
    }
    canvas.drawLine(Offset(px - 4, pt + 10), Offset(px + pw + 4, pt + 10), Paint()..color = Colors.white70..strokeWidth = 1.2);
    for (final double dx in <double>[-5, 0, 5]) {
      canvas.drawCircle(Offset(px + pw / 2 + dx, pt + 3), 1.8, Paint()..color = const Color(0xFFF59E0B));
    }
    for (int i = 0; i < balls.length; i++) {
      final ReportBall b = balls[i];
      if (b.pitchNorm == null) continue;
      final double z = b.pitchNorm!.clamp(0.03, 0.97).toDouble();
      final double lx = (b.lineNorm ?? (((i % 5) - 2) * 0.22)).clamp(-0.9, 0.9).toDouble();
      final Offset c = Offset(px + pw * (0.5 + lx * 0.42), pt + ph * z);
      final Color col = b.isWicket ? const Color(0xFFFF4D4F)
          : (b.isWide || b.isNoBall) ? const Color(0xFFF59E0B)
          : b.runs >= 6 ? const Color(0xFFC084FC)
          : b.runs == 4 ? const Color(0xFF00E5A0)
          : b.runs > 0 ? const Color(0xFF38BDF8) : const Color(0xFF94A3B8);
      final double rad = b.isWicket ? 4.8 : 3.8;
      canvas.drawCircle(c, rad, Paint()..color = col);
      canvas.drawCircle(c, rad, Paint()..color = const Color(0xCC0D1522)..style = PaintingStyle.stroke..strokeWidth = 0.8);
    }
  }

  @override
  bool shouldRepaint(covariant _PitchMapPainter oldDelegate) => oldDelegate.balls.length != balls.length;
}

class _WagonWheelPainter extends CustomPainter {
  final List<ReportBall> balls;
  const _WagonWheelPainter(this.balls);

  @override
  void paint(Canvas canvas, Size size) {
    final Offset center = Offset(size.width / 2, size.height / 2);
    final double r = math.min(size.width, size.height) * 0.44;
    canvas.drawCircle(center, r, Paint()..color = const Color(0xFF0A241E));
    canvas.drawCircle(center, r, Paint()..color = const Color(0xFF00E5A0)..style = PaintingStyle.stroke..strokeWidth = 1.4);
    canvas.drawCircle(center, r * 0.5, Paint()..color = const Color(0x55FFFFFF)..style = PaintingStyle.stroke..strokeWidth = 0.9);
    canvas.drawRect(Rect.fromCenter(center: center, width: 10, height: 22), Paint()..color = const Color(0xFF5A4E3C));
    for (final ReportBall b in balls) {
      if (b.shotAngle == null || b.runs <= 0) continue;
      final double frac = b.runs >= 6 ? 1.0 : b.runs == 4 ? 0.96 : b.runs == 3 ? 0.72 : b.runs == 2 ? 0.56 : 0.42;
      final Color col = b.runs >= 6 ? const Color(0xFFC084FC)
          : b.runs == 4 ? const Color(0xFF00E5A0)
          : b.runs == 3 ? const Color(0xFF38BDF8)
          : b.runs == 2 ? const Color(0xFF22D3EE) : const Color(0xFFE2E8F0);
      final double sw = b.runs >= 6 ? 2.2 : b.runs == 4 ? 2.0 : 1.5;
      final Offset end = Offset(center.dx + math.cos(b.shotAngle!) * r * frac, center.dy + math.sin(b.shotAngle!) * r * frac);
      canvas.drawLine(center, end, Paint()..color = col..strokeWidth = sw..strokeCap = StrokeCap.round);
      canvas.drawCircle(end, 2.2, Paint()..color = col);
    }
  }

  @override
  bool shouldRepaint(covariant _WagonWheelPainter oldDelegate) => oldDelegate.balls.length != balls.length;
}

class AiMatchReportCard extends StatelessWidget {
  final String battingTeam, bowlingTeam;
  final int teamRuns, teamWkts, legalBalls, extras;
  final bool isSecondInnings;
  final int? target;
  final List<ReportBatter> batters;
  final List<ReportBowler> bowlers;
  final List<ReportBall> balls;

  const AiMatchReportCard({
    super.key, required this.battingTeam, required this.bowlingTeam,
    required this.teamRuns, required this.teamWkts, required this.legalBalls, required this.extras,
    required this.isSecondInnings, this.target,
    required this.batters, required this.bowlers, required this.balls,
  });

  Widget _statBox(String label, String name, String stat, Color col) => Expanded(
    child: Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: const Color(0xFF142033), borderRadius: BorderRadius.circular(10), border: Border.all(color: col.withAlpha(110))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
        Text(label, style: TextStyle(color: col, fontSize: 9.5, fontWeight: FontWeight.w800)),
        const SizedBox(height: 3),
        Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w800)),
        Text(stat, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70, fontSize: 10)),
      ]),
    ),
  );

  Widget _chip(String txt, Color col) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    decoration: BoxDecoration(color: const Color(0xFF162235), borderRadius: BorderRadius.circular(8), border: Border.all(color: col.withAlpha(120))),
    child: Text(txt, style: TextStyle(color: col, fontSize: 10, fontWeight: FontWeight.w700)),
  );

  Widget _chartPanel(String title, Color col, bool ok, String empty, CustomPainter painter) => Container(
    height: 170,
    padding: const EdgeInsets.all(8),
    decoration: BoxDecoration(color: const Color(0xFF121D2E), borderRadius: BorderRadius.circular(12), border: Border.all(color: const Color(0xFF1F3554))),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
      Text(title, style: TextStyle(color: col, fontSize: 9.5, fontWeight: FontWeight.w800)),
      const SizedBox(height: 5),
      Expanded(child: ok ? CustomPaint(size: Size.infinite, painter: painter)
          : Center(child: Text(empty, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white54, fontSize: 10.5)))),
    ]),
  );

  @override
  Widget build(BuildContext context) {
    final AiMatchReportData r = AiMatchReportEngine.generate(
      battingTeam: battingTeam, bowlingTeam: bowlingTeam,
      teamRuns: teamRuns, teamWkts: teamWkts, legalBalls: legalBalls, extras: extras,
      isSecondInnings: isSecondInnings, target: target,
      batters: batters, bowlers: bowlers, balls: balls,
    );
    final Widget pMap = _chartPanel('PITCH MAP (${r.trackedPitchBalls} balls)', const Color(0xFF38BDF8), r.trackedPitchBalls > 0, 'Ball track hone par\npitch dots dikhenge', _PitchMapPainter(balls));
    final Widget wWheel = _chartPanel('WAGON WHEEL (${r.trackedShots} shots)', const Color(0xFF00E5A0), r.trackedShots > 0, 'Runs banne par\nshot wheel dikhega', _WagonWheelPainter(balls));

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: const Color(0xFF0D1522), borderRadius: BorderRadius.circular(16), border: Border.all(color: const Color(0xFF1F3554), width: 1.3)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: <Widget>[
        Row(children: <Widget>[
          const Icon(Icons.analytics, color: Color(0xFF38BDF8), size: 18),
          const SizedBox(width: 6),
          const Text('AI MATCH REPORT & COACH', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 12, fontWeight: FontWeight.w900)),
          const Spacer(),
          Text('$battingTeam v $bowlingTeam', style: const TextStyle(color: Colors.white60, fontSize: 10, fontWeight: FontWeight.w700)),
        ]),
        const SizedBox(height: 10),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            gradient: const LinearGradient(colors: <Color>[Color(0xFF1A2942), Color(0xFF102032)]),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0xFFF59E0B)),
          ),
          child: Row(children: <Widget>[
            const Icon(Icons.emoji_events, color: Color(0xFFF59E0B), size: 28),
            const SizedBox(width: 10),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
              const Text('PLAYER OF THE MATCH (AI)', style: TextStyle(color: Color(0xFFF59E0B), fontSize: 9.5, fontWeight: FontWeight.w800)),
              Text(r.pomName, style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w900)),
              Text(r.pomStat, style: const TextStyle(color: Colors.white70, fontSize: 11)),
            ])),
          ]),
        ),
        const SizedBox(height: 8),
        Row(children: <Widget>[
          _statBox('TOP BATTER', r.topBatterName, r.topBatterStat, const Color(0xFF00E5A0)),
          const SizedBox(width: 8),
          _statBox('BEST BOWLER', r.bestBowlerName, r.bestBowlerStat, const Color(0xFFC084FC)),
        ]),
        const SizedBox(height: 8),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(color: const Color(0xFF142033), borderRadius: BorderRadius.circular(10)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
            Text(r.hinglishSummary, style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700)),
            const SizedBox(height: 2),
            Text('Turning Point: ${r.turningPoint}', style: const TextStyle(color: Colors.white70, fontSize: 10.5)),
          ]),
        ),
        const SizedBox(height: 10),
        LayoutBuilder(builder: (BuildContext ctx, BoxConstraints bc) => bc.maxWidth >= 340
            ? Row(children: <Widget>[Expanded(child: pMap), const SizedBox(width: 8), Expanded(child: wWheel)])
            : Column(children: <Widget>[pMap, const SizedBox(height: 8), wWheel])),
        const SizedBox(height: 8),
        Wrap(spacing: 6, runSpacing: 6, children: <Widget>[
          _chip('Yorker: ${r.yorkerCount}', const Color(0xFFFF4D4F)),
          _chip('Full: ${r.fullCount}', const Color(0xFFF59E0B)),
          _chip('Good: ${r.goodCount}', const Color(0xFF38BDF8)),
          _chip('Short: ${r.shortCount}', const Color(0xFFC084FC)),
          if (r.avgSpeed > 0) _chip('Avg ${r.avgSpeed.toStringAsFixed(1)} | Max ${r.maxSpeed.toStringAsFixed(1)} km/h', const Color(0xFF00E5A0)),
        ]),
        const SizedBox(height: 10),
        const Text('AI BOWLING COACH TIPS', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10, fontWeight: FontWeight.w800)),
        const SizedBox(height: 4),
        ...r.coachTips.map((String tip) => Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
            const Text('• ', style: TextStyle(color: Color(0xFF00E5A0), fontSize: 11.5)),
            Expanded(child: Text(tip, style: const TextStyle(color: Color(0xFFE2E8F0), fontSize: 11))),
          ]),
        )),
      ]),
    );
  }
}

Future<void> showAiMatchReport(
  BuildContext context, {
  required String battingTeam, required String bowlingTeam,
  required int teamRuns, required int teamWkts, required int legalBalls, required int extras,
  required bool isSecondInnings, int? target,
  required List<ReportBatter> batters, required List<ReportBowler> bowlers, required List<ReportBall> balls,
}) => showDialog<void>(
  context: context,
  builder: (BuildContext ctx) => Dialog(
    backgroundColor: Colors.transparent,
    insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 520),
      child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: <Widget>[
        AiMatchReportCard(
          battingTeam: battingTeam, bowlingTeam: bowlingTeam,
          teamRuns: teamRuns, teamWkts: teamWkts, legalBalls: legalBalls, extras: extras,
          isSecondInnings: isSecondInnings, target: target,
          batters: batters, bowlers: bowlers, balls: balls,
        ),
        TextButton(onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('CLOSE', style: TextStyle(color: Colors.white70, fontWeight: FontWeight.w800))),
      ])),
    ),
  ),
);
