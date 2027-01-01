enum VoiceCommandType {
  runs,
  wicket,
  wide,
  noBall,
  undo,
  unknown,
}

class VoiceScoreCommand {
  final VoiceCommandType type;
  final int runs;
  final String label;
  final String rawText;
  final String dismissalHint;

  const VoiceScoreCommand({
    required this.type,
    required this.runs,
    required this.label,
    required this.rawText,
    this.dismissalHint = '',
  });

  bool get isValid => type != VoiceCommandType.unknown;
}

class AiVoiceScorer {
  /// Parses English, Hinglish & Hindi cricket voice commands into scoring actions
  static VoiceScoreCommand parse(String spoken) {
    final String raw = spoken.trim();
    if (raw.isEmpty) {
      return const VoiceScoreCommand(
        type: VoiceCommandType.unknown,
        runs: 0,
        label: '?',
        rawText: '',
      );
    }

    final String t = raw.toLowerCase().replaceAll(RegExp(r'[^\w\s\u0900-\u097F]'), ' ');

    // 1. Undo
    if (_hasAny(t, ['undo', 'wapas', 'vapas', 'galti', 'cancel', 'delete last', 'वापस'])) {
      return VoiceScoreCommand(
        type: VoiceCommandType.undo,
        runs: 0,
        label: 'UNDO',
        rawText: raw,
      );
    }

    final int? extraRuns = _extractRuns(t);

    // 2. No Ball
    if (_hasAny(t, ['no ball', 'noball', 'no-ball', 'free hit', 'नो बॉल', 'नोबॉल'])) {
      final int r = extraRuns ?? 0;
      return VoiceScoreCommand(
        type: VoiceCommandType.noBall,
        runs: r,
        label: r > 0 ? 'NB+$r' : 'NB',
        rawText: raw,
      );
    }

    // 3. Wide
    if (_hasAny(t, ['wide', 'waid', 'white ball', 'वाइड', 'वाइट'])) {
      final int r = extraRuns ?? 0;
      return VoiceScoreCommand(
        type: VoiceCommandType.wide,
        runs: r,
        label: r > 0 ? 'WD+$r' : 'WD',
        rawText: raw,
      );
    }

    // 4. Wicket / Out
    if (_hasAny(t, [
      'out', 'wicket', 'bowled', 'bold', 'caught', 'catch',
      'lbw', 'stumped', 'run out', 'runout', 'clean bowled',
      'आउट', 'विकेट', 'बोल्ड', 'कैच'
    ])) {
      String hint = 'OUT';
      if (_hasAny(t, ['bowled', 'bold', 'बोल्ड'])) hint = 'BOWLED';
      else if (_hasAny(t, ['caught', 'catch', 'कैच'])) hint = 'CAUGHT';
      else if (_hasAny(t, ['lbw'])) hint = 'LBW';
      else if (_hasAny(t, ['stumped'])) hint = 'STUMPED';
      else if (_hasAny(t, ['run out', 'runout'])) hint = 'RUN OUT';

      return VoiceScoreCommand(
        type: VoiceCommandType.wicket,
        runs: 0,
        label: 'W',
        rawText: raw,
        dismissalHint: hint,
      );
    }

    // 5. Normal Runs (0 to 6)
    if (extraRuns != null) {
      return VoiceScoreCommand(
        type: VoiceCommandType.runs,
        runs: extraRuns,
        label: '$extraRuns',
        rawText: raw,
      );
    }

    return VoiceScoreCommand(
      type: VoiceCommandType.unknown,
      runs: 0,
      label: '?',
      rawText: raw,
    );
  }

  static int? _extractRuns(String t) {
    if (_hasAny(t, ['six', 'sixer', 'chhakka', 'chakka', 'chaka', 'छक्का', 'छह', '6'])) return 6;
    if (_hasAny(t, ['four', 'for', 'boundary', 'chauka', 'choka', 'चौका', 'चार', '4'])) return 4;
    if (_hasAny(t, ['three', 'triple', 'teen', 'तीन', '3'])) return 3;
    if (_hasAny(t, ['two', 'double', 'do run', 'do ', ' दो', 'दो ', '2'])) return 2;
    if (_hasAny(t, ['one', 'single', 'ek', 'एक', '1'])) return 1;
    if (_hasAny(t, ['dot', 'zero', 'no run', 'khaali', 'khali', 'डॉट', 'जीरो', '0'])) return 0;
    return null;
  }

  static bool _hasAny(String text, List<String> words) {
    final String padded = ' $text ';
    for (final String w in words) {
      if (w.contains(' ') || w.length >= 3) {
        if (text.contains(w)) return true;
      } else {
        if (padded.contains(' $w ')) return true;
      }
    }
    return false;
  }
}
