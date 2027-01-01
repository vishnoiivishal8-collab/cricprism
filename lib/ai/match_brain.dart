import 'dart:math' as math;
import 'package:flutter/material.dart';

class AiWinPrediction {
  final double battingWinPct;
  final double bowlingWinPct;
  final int projectedScore;
  final String pressureLevel;
  final double pressureScore;
  final String momentumTag;
  final String tacticalTip;

  const AiWinPrediction({
    required this.battingWinPct,
    required this.bowlingWinPct,
    required this.projectedScore,
    required this.pressureLevel,
    required this.pressureScore,
    required this.momentumTag,
    required this.tacticalTip,
  });
}

class AiMatchBrain {
  /// Pro Offline Win Probability, Projected Score & Pressure Engine
  static AiWinPrediction predict({
    required int runs,
    required int wickets,
    required int ballsBowled,
    required int totalBalls,
    required bool isSecondInnings,
    int? target,
    int maxWickets = 10,
  }) {
    final int safeTotal = math.max(6, totalBalls);
    final int safeBalls = ballsBowled.clamp(0, safeTotal).toInt();
    final int ballsLeft = math.max(0, safeTotal - safeBalls);
    final int wktsLeft = math.max(0, maxWickets - wickets);
    final double oversBowled = safeBalls / 6.0;
    final double oversLeft = ballsLeft / 6.0;
    final double totalOvers = safeTotal / 6.0;
    final double crr = oversBowled > 0 ? runs / oversBowled : 0.0;

    // 1st Innings: Par projection + Momentum estimate
    if (!isSecondInnings || target == null || target <= 0) {
      final double baseParRR = totalOvers <= 10 ? 8.5 : (totalOvers <= 20 ? 7.8 : 6.0);
      final double wktFactor = 0.45 + 0.55 * (wktsLeft / math.max(1, maxWickets));
      final double blendedRR = oversBowled < 1.0
          ? baseParRR
          : (crr * 0.65 + baseParRR * 0.35) * wktFactor;
      final int projected = (runs + blendedRR * oversLeft).round();
      final double parTotal = baseParRR * totalOvers;
      final double diffRatio = (projected - parTotal) / math.max(15.0, parTotal * 0.25);
      final double batProb = _sigmoid(diffRatio * 1.15).clamp(0.08, 0.92).toDouble();

      final double pressure = (1.0 - wktFactor + (crr < baseParRR * 0.75 ? 0.25 : 0.0))
          .clamp(0.1, 0.95)
          .toDouble();

      String tip = 'Strike rotate karte raho, platform set hai.';
      if (wktsLeft <= 3) {
        tip = 'Wickets kam bache hain — partnerships par focus zaroori.';
      } else if (oversLeft <= 3 && wktsLeft >= 5) {
        tip = 'Death overs! Hard hitting se +25 extra runs ban sakte hain.';
      } else if (crr > baseParRR + 1.5) {
        tip = 'Batting full control mein — bowler ko yorker/slower try karna chahiye.';
      }

      return AiWinPrediction(
        battingWinPct: batProb * 100.0,
        bowlingWinPct: (1.0 - batProb) * 100.0,
        projectedScore: math.max(runs, projected),
        pressureLevel: _pressureLabel(pressure),
        pressureScore: pressure,
        momentumTag: batProb >= 0.58
            ? 'Batting On Top'
            : (batProb <= 0.42 ? 'Bowling Dominance' : 'Even Contest'),
        tacticalTip: tip,
      );
    }

    // 2nd Innings (Chase Engine)
    final int runsNeeded = math.max(0, target - runs);
    if (runsNeeded == 0) {
      return AiWinPrediction(
        battingWinPct: 100.0,
        bowlingWinPct: 0.0,
        projectedScore: runs,
        pressureLevel: 'DONE',
        pressureScore: 0.0,
        momentumTag: 'Target Chased!',
        tacticalTip: 'Match jeet liya gaya hai.',
      );
    }
    if (ballsLeft == 0 || wktsLeft == 0) {
      return AiWinPrediction(
        battingWinPct: 0.0,
        bowlingWinPct: 100.0,
        projectedScore: runs,
        pressureLevel: 'DONE',
        pressureScore: 1.0,
        momentumTag: 'Defended Successfully!',
        tacticalTip: 'Bowling team ne target defend kar liya.',
      );
    }

    final double reqRR = runsNeeded / (ballsLeft / 6.0);
    final double wktRatio = wktsLeft / math.max(1, maxWickets);
    // Higher wickets in hand => higher chaseable RR threshold
    final double comfortRR = 5.5 + (wktRatio * 5.2);
    final double progressFactor = 0.7 + 0.9 * (safeBalls / safeTotal);
    final double z = ((comfortRR - reqRR) * 0.42 * progressFactor) + ((wktRatio - 0.5) * 1.4);
    final double batProb = _sigmoid(z).clamp(0.02, 0.98).toDouble();

    final double pressure = ((reqRR / 14.0) * 0.65 + (1.0 - wktRatio) * 0.35)
        .clamp(0.08, 0.98)
        .toDouble();

    final int projected = oversBowled > 0
        ? (runs + crr * oversLeft).round()
        : (runs + (comfortRR * 0.85) * oversLeft).round();

    String tag = 'Nail-Biter Thriller';
    String tip = 'Har dot ball bowling side ko aage laayegi.';
    if (batProb >= 0.70) {
      tag = 'Chase Under Control';
      tip = 'Singles lete raho, risk lene ki zaroorat nahi.';
    } else if (batProb <= 0.30) {
      tag = 'Bowling In Command';
      tip = 'Batting ko har over mein kam se kam 2 boundaries chahiye.';
    } else if (ballsLeft <= 12) {
      tag = 'Last-Over Drama';
      tip = 'Yorker aur wide line sabse safe bowling option hai.';
    }

    return AiWinPrediction(
      battingWinPct: batProb * 100.0,
      bowlingWinPct: (1.0 - batProb) * 100.0,
      projectedScore: projected,
      pressureLevel: _pressureLabel(pressure),
      pressureScore: pressure,
      momentumTag: tag,
      tacticalTip: tip,
    );
  }

  /// Dynamic Hinglish TV-Style Auto Commentary
  static String generateCommentary({
    required String event,
    String batter = 'Batter',
    String bowler = 'Bowler',
    int? runsNeeded,
    int? ballsLeft,
    int seed = 0,
  }) {
    final String ev = event.trim().toUpperCase();
    final List<String> lines;
    if (ev == '6') {
      lines = [
        'SIX! $batter ne utha kar maar diya — seedha boundary ke paar!',
        'BOOM! $bowler ki ball par shaandar chhakka, crowd jhoom utha!',
        'CLEAN HIT! $batter ke bat ke bilkul beech se gaya, 6 runs!',
      ];
    } else if (ev == '4') {
      lines = [
        'FOUR! Gap dhoondha aur ball bullet ki tarah boundary par!',
        'CLASSY! $batter ka zabardast shot, $bowler ke paas koi jawab nahi.',
        'CHAUKA! Timing dekho is shot ki — 4 runs pakke!',
      ];
    } else if (ev == 'W' || ev == 'OUT') {
      lines = [
        'OUT! Bada wicket! $bowler ne $batter ko chalta kiya — match mein twist!',
        'GONE! $bowler ki kamal ki delivery, batting camp mein sannata!',
        'WICKET! Breakthrough mil gaya — momentum ab bowling side ke paas!',
      ];
    } else if (ev.startsWith('WD')) {
      lines = [
        'Wide ball! $bowler line se bhatke, extra run batting team ko.',
        'Off-side ke kaafi bahar — umpire ke dono haath fail gaye, Wide!',
      ];
    } else if (ev.startsWith('NB')) {
      lines = [
        'NO BALL! $bowler ka pair line se aage — ab FREE HIT aayegi!',
        'Overstepped! Extra run aur agali ball par $batter ko muft mauka!',
      ];
    } else if (ev == '0') {
      lines = [
        'Dot ball! $bowler ki tight line, pressure dheere-dheere badh raha hai.',
        'Koi run nahi — $bowler ne $batter ko baandh kar rakha hai.',
      ];
    } else {
      lines = [
        'Smart cricket — $batter ne gap mein khel kar $ev run churaya.',
        'Achhi running between the wickets, scoreboard par $ev run juda.',
      ];
    }

    String base = lines[seed.abs() % lines.length];
    if (runsNeeded != null &&
        ballsLeft != null &&
        runsNeeded > 0 &&
        ballsLeft > 0 &&
        ballsLeft <= 12) {
      base = '$base ($runsNeeded needed off $ballsLeft balls!)';
    }
    return base;
  }

  static double _sigmoid(double x) => 1.0 / (1.0 + math.exp(-x));

  static String _pressureLabel(double p) {
    if (p >= 0.78) return 'EXTREME';
    if (p >= 0.56) return 'HIGH';
    if (p >= 0.34) return 'MEDIUM';
    return 'LOW';
  }
}

/// Broadcast-Grade Pro AI HUD Widget (Drop anywhere on Live Score Screen)
class AiMatchHudCard extends StatelessWidget {
  final String battingTeam;
  final String bowlingTeam;
  final int runs;
  final int wickets;
  final int ballsBowled;
  final int totalBalls;
  final bool isSecondInnings;
  final int? target;
  final String? lastCommentary;

  const AiMatchHudCard({
    super.key,
    required this.battingTeam,
    required this.bowlingTeam,
    required this.runs,
    required this.wickets,
    required this.ballsBowled,
    required this.totalBalls,
    required this.isSecondInnings,
    this.target,
    this.lastCommentary,
  });

  @override
  Widget build(BuildContext context) {
    final AiWinPrediction pred = AiMatchBrain.predict(
      runs: runs,
      wickets: wickets,
      ballsBowled: ballsBowled,
      totalBalls: totalBalls,
      isSecondInnings: isSecondInnings,
      target: target,
    );

    final int batFlex = pred.battingWinPct.round().clamp(1, 99).toInt();
    final int bowlFlex = (100 - batFlex).clamp(1, 99).toInt();

    final Color pressureColor = pred.pressureLevel == 'EXTREME'
        ? const Color(0xFFFF4D4F)
        : (pred.pressureLevel == 'HIGH'
            ? const Color(0xFFFFA940)
            : const Color(0xFF00E5A0));

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF0D1522),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF1F3554), width: 1.2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.auto_awesome, color: Color(0xFF38BDF8), size: 16),
              const SizedBox(width: 6),
              const Text(
                'AI MATCH BRAIN',
                style: TextStyle(
                  color: Color(0xFF38BDF8),
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.0,
                ),
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: const Color(0xFF162235),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: pressureColor, width: 1),
                ),
                child: Text(
                  'PRESSURE: ${pred.pressureLevel}',
                  style: TextStyle(
                    color: pressureColor,
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  '$battingTeam ${pred.battingWinPct.toStringAsFixed(0)}%',
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Color(0xFF00E5A0),
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Text(
                pred.momentumTag,
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Expanded(
                child: Text(
                  '${pred.bowlingWinPct.toStringAsFixed(0)}% $bowlingTeam',
                  textAlign: TextAlign.right,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Color(0xFFF59E0B),
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: SizedBox(
              height: 8,
              child: Row(
                children: [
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
          const SizedBox(height: 8),
          Row(
            children: [
              Text(
                isSecondInnings && target != null
                    ? 'Proj: ${pred.projectedScore} / Target: $target'
                    : 'AI Projected: ${pred.projectedScore}',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '• ${pred.tacticalTip}',
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white60, fontSize: 11),
                ),
              ),
            ],
          ),
          if (lastCommentary != null && lastCommentary!.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: const Color(0xFF142033),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '🎙️ $lastCommentary',
                style: const TextStyle(color: Color(0xFFE2E8F0), fontSize: 11.5),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
