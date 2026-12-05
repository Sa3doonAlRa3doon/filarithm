class OcrMaterialDetection {
  const OcrMaterialDetection({
    required this.toolIndex,
    required this.weightMg,
    required this.confidenceBasisPoints,
    required this.provenance,
    this.materialType,
    this.colorName,
    this.colorHex,
  });

  final int toolIndex;
  final int weightMg;
  final String? materialType;
  final String? colorName;
  final String? colorHex;
  final int confidenceBasisPoints;
  final String provenance;

  bool get hasResolvedColor => colorHex != null || colorName != null;
}

class OcrEstimate {
  const OcrEstimate({
    required this.rawText,
    required this.durationSeconds,
    required this.weightsMg,
    required this.confidenceBasisPoints,
    this.materials = const [],
    this.durationProvenance,
    this.sampledHexColors = const [],
    this.measurementsDisagree = false,
    this.isLineTypeBreakdown = false,
  });

  final String rawText;
  final int? durationSeconds;
  final List<int> weightsMg;
  final int confidenceBasisPoints;
  final List<OcrMaterialDetection> materials;
  final String? durationProvenance;
  final List<String> sampledHexColors;
  final bool measurementsDisagree;
  final bool isLineTypeBreakdown;

  bool get needsConfirmation =>
      durationSeconds == null ||
      weightsMg.isEmpty ||
      measurementsDisagree ||
      materials.any((material) => !material.hasResolvedColor) ||
      confidenceBasisPoints < 9000;
}

class OcrPostProcessor {
  const OcrPostProcessor();

  /// Selects the strongest result from several independent OCR passes.
  ///
  /// Camera captures can produce a perfectly readable headline in one pass
  /// and a better weight/table reading in another.  Keep this decision in the
  /// pure post-processor so Android, Windows, and Ubuntu use the same scoring
  /// rules and can be covered by deterministic tests.
  OcrEstimate selectBest(Iterable<OcrEstimate> candidates) {
    final values = candidates.toList(growable: false);
    if (values.isEmpty) {
      throw ArgumentError.value(candidates, 'candidates', 'must not be empty');
    }
    int scoreFor(OcrEstimate candidate) {
      final matches = values.where(
        (other) =>
            candidate.durationSeconds != null &&
            candidate.durationSeconds == other.durationSeconds &&
            candidate.weightsMg.isNotEmpty &&
            _sameWeights(candidate, other),
      );
      return _accuracyScore(candidate) +
          (matches.length - 1).clamp(0, 3) * 1200;
    }

    var best = values.first;
    var bestScore = scoreFor(best);
    for (final candidate in values.skip(1)) {
      final score = scoreFor(candidate);
      if (score > bestScore) {
        best = candidate;
        bestScore = score;
      }
    }
    // A verified line-type layout lets us combine complementary headline
    // reads without treating a table row as an independent measurement.
    if (best.isLineTypeBreakdown &&
        (best.durationSeconds == null || best.weightsMg.isEmpty)) {
      final times = values
          .where(
            (value) => value.durationProvenance == 'printing time headline',
          )
          .map((value) => value.durationSeconds)
          .whereType<int>()
          .toSet();
      final totals = values
          .where(
            (value) => value.isLineTypeBreakdown && value.weightsMg.length == 1,
          )
          .map((value) => value.weightsMg.single)
          .toSet();
      if (times.length == 1 && totals.length == 1) {
        final time = values.firstWhere(
          (value) => value.durationSeconds == times.single,
        );
        final total = values.firstWhere(
          (value) => value.isLineTypeBreakdown && value.weightsMg.length == 1,
        );
        return OcrEstimate(
          rawText: [time.rawText, total.rawText].join('\n\n'),
          durationSeconds: times.single,
          weightsMg: total.weightsMg,
          confidenceBasisPoints: 7900,
          materials: total.materials,
          durationProvenance: time.durationProvenance,
          isLineTypeBreakdown: true,
        );
      }
    }
    final disagrees = values.any((other) {
      final durationDiffers =
          best.durationSeconds != null &&
          other.durationSeconds != null &&
          best.durationSeconds != other.durationSeconds;
      final weightDiffers =
          best.weightsMg.isNotEmpty &&
          other.weightsMg.isNotEmpty &&
          !_sameWeights(best, other);
      return durationDiffers || weightDiffers;
    });
    if (!disagrees) return best;
    return OcrEstimate(
      rawText: best.rawText,
      durationSeconds: best.durationSeconds,
      weightsMg: best.weightsMg,
      confidenceBasisPoints: best.confidenceBasisPoints,
      materials: best.materials,
      durationProvenance: best.durationProvenance,
      sampledHexColors: best.sampledHexColors,
      isLineTypeBreakdown: best.isLineTypeBreakdown,
      measurementsDisagree: true,
    );
  }

  bool _sameWeights(OcrEstimate a, OcrEstimate b) =>
      a.weightsMg.length == b.weightsMg.length &&
      Iterable<int>.generate(a.weightsMg.length)
          .every((index) => a.weightsMg[index] == b.weightsMg[index]);

  int _accuracyScore(OcrEstimate estimate) {
    var score = estimate.confidenceBasisPoints;
    if (estimate.durationSeconds != null && estimate.durationSeconds! > 0) {
      score += 4_000;
    }
    if (estimate.weightsMg.isNotEmpty &&
        estimate.weightsMg.every((weight) => weight > 0)) {
      score += 4_000;
    }
    if (estimate.durationProvenance == 'printing time headline') score += 1200;
    if (estimate.materials.any((material) => material.hasResolvedColor)) {
      score += 500;
    }
    if (estimate.needsConfirmation) score -= 750;
    return score;
  }

  OcrEstimate parse(
    String text, {
    List<String> sampledHexColors = const [],
    bool lineTypeContext = false,
  }) {
    // Creality Print's Preview contains a total filament row followed by a
    // Line Type table.  The table values are material-use contributions, not
    // separate spools.  Treating every row as a tool would double-count the
    // quote, so detect that layout and prefer its single total.
    final normalizedText = _normalizeNumbers(text);
    final lines = normalizedText.split(RegExp(r'\r?\n'));
    final withUnits = RegExp(
      r'(?<![\d.,-])(\d+(?:[.,]\d+)?)[ \t]*(kg|mg|grams?|g)\b',
      caseSensitive: false,
    );
    final labelledWithoutUnits = RegExp(
      r'\b(?:filament(?:\s+(?:wt|weight|used))?|weight|mass|material\s+weight)\s*[:=]?\s*(\d+(?:[.,]\d+)?)(?![\d.,]|[ \t]*(?:mm|cm|m|kg|AED)\b)',
      caseSensitive: false,
    );
    final lowerLines = lines.map((line) => line.toLowerCase()).toList();
    final hasCrealityLineTypeRows = RegExp(
      r'\b(?:inner\s+wall|outer\s+wall|overhang\s+wall|sparse\s+infill|internal\s+solid\s+infill|top\s+surface|bottom\s+surface|support\s+interface|internal\s+bridge|gap\s+infill)\b',
      caseSensitive: false,
    ).hasMatch(normalizedText);
    final isLineTypeBreakdown =
        lineTypeContext ||
        hasCrealityLineTypeRows ||
        lowerLines.asMap().entries.any((entry) {
          if (!entry.value.contains('line type')) return false;
          // OCR can put the table title and column headings in separate blocks.
          final following = lowerLines.skip(entry.key).take(4);
          return following.any((line) => line.contains('weight'));
        }) ||
        RegExp(r'line\s*type[\s\S]{0,120}\bweight\b')
            .hasMatch(normalizedText.toLowerCase());
    final totalWeightPattern = RegExp(
      r'\b(?:filament\s*(?:w[tl1]|weight|used|total)|total\s+filament|material\s+weight)[ \t]*[:=]?[ \t]*(?:\r?\n[ \t]*)?(\d+(?:[.,]\d+)?)(?![\d.,]|[ \t]*(?:mm|cm|m|AED)\b)[ \t]*(kg|mg|grams?|g)?\b',
      caseSensitive: false,
    );
    final weights = <int>[];
    final materialRows = <String>[];
    var summaryMismatch = false;
    if (isLineTypeBreakdown) {
      final total = totalWeightPattern.firstMatch(normalizedText);
      if (total != null) {
        _addWeight(weights, total.group(1), unit: total.group(2));
      }
      if (weights.isNotEmpty) materialRows.add('');
    } else {
      final summaries = <int>[];
      final summaryLabel = RegExp(
        r'^\s*(?:grand\s+)?total(?:\s+(?:filament|weight|material))?\b',
        caseSensitive: false,
      );
      for (final row in lines) {
        final matches = withUnits.allMatches(row).toList();
        final rowWeights = <int>[];
        if (matches.isNotEmpty) {
          for (final match in matches) {
            _addWeight(rowWeights, match.group(1), unit: match.group(2));
          }
        } else {
          final match = labelledWithoutUnits.firstMatch(row);
          if (match != null) _addWeight(rowWeights, match.group(1));
        }
        if (summaryLabel.hasMatch(row) && rowWeights.length == 1) {
          summaries.add(rowWeights.single);
          continue;
        }
        weights.addAll(rowWeights);
        materialRows.addAll(
          List.filled(rowWeights.length, rowWeights.length == 1 ? row : ''),
        );
      }
      if (summaries.isNotEmpty) {
        final total = summaries.first;
        final detail = weights.fold<int>(0, (sum, weight) => sum + weight);
        final tolerance = weights.length * 10; // Allow gram-display rounding.
        summaryMismatch =
            summaries.any((value) => value != total) ||
            (weights.isNotEmpty && (total - detail).abs() > tolerance);
        if (weights.isEmpty || summaryMismatch) {
          weights
            ..clear()
            ..add(total);
          materialRows
            ..clear()
            ..add('');
        }
      }
    }

    int? duration;
    String? durationProvenance;
    final headlineDuration = _parseLabelledDuration(normalizedText);
    if (headlineDuration != null) {
      duration = headlineDuration;
      durationProvenance = 'printing time headline';
    }
    final human =
        RegExp(
              r'(?<![\d.,])(?=\d)(?:(\d+)\s*h(?:ours?)?)?[ \t]*(?:(\d+)\s*m(?:in(?:utes?)?)?)?[ \t]*(?:(\d+)\s*s(?:ec(?:onds?)?)?)?(?![a-z\d])',
              caseSensitive: false,
            )
            .allMatches(normalizedText)
            .where((match) => match.group(0)!.trim().isNotEmpty);
    for (final match in isLineTypeBreakdown ? const <RegExpMatch>[] : human) {
      if (duration != null) break;
      if (match.group(1) != null ||
          match.group(2) != null ||
          match.group(3) != null) {
        duration =
            (int.tryParse(match.group(1) ?? '') ?? 0) * 3600 +
            (int.tryParse(match.group(2) ?? '') ?? 0) * 60 +
            (int.tryParse(match.group(3) ?? '') ?? 0);
        durationProvenance = 'human duration';
        if (duration > 0) break;
      }
    }
    if (duration == null && !isLineTypeBreakdown) {
      duration = _clockSeconds(normalizedText);
      if (duration != null) durationProvenance = 'HH:MM:SS';
    }
    if (duration == null && !isLineTypeBreakdown) {
      duration = _shortClockSeconds(normalizedText);
      if (duration != null) durationProvenance = 'HH:MM';
    }

    final materialTypes = RegExp(
      r'\b(PLA\+?|PETG|ABS|ASA|TPU|TPE|PA(?:6|12)?|NYLON|PC|PVA|HIPS)\b',
      caseSensitive: false,
    );
    final colorNames = RegExp(
      r'\b(black|white|red|green|blue|yellow|orange|purple|violet|pink|magenta|cyan|teal|brown|grey|gray|silver|gold|beige|natural|transparent|clear)\b',
      caseSensitive: false,
    );
    final textHexColors = RegExp(r'#[0-9a-fA-F]{6}\b');
    final materials = <OcrMaterialDetection>[
      for (var index = 0; index < weights.length; index++)
        _readMaterial(
          index,
          weights[index],
          materialRows[index],
          isLineTypeBreakdown,
          materialTypes,
          colorNames,
          textHexColors,
        ),
    ];

    final confidence = duration != null && weights.isNotEmpty
        ? 9200
        : duration != null || weights.isNotEmpty
        ? 6500
        : 2000;
    return OcrEstimate(
      rawText: text,
      durationSeconds: duration,
      weightsMg: weights,
      confidenceBasisPoints: confidence,
      materials: materials,
      durationProvenance: durationProvenance,
      sampledHexColors: isLineTypeBreakdown
          ? const []
          : List.unmodifiable(sampledHexColors),
      isLineTypeBreakdown: isLineTypeBreakdown,
      measurementsDisagree: summaryMismatch,
    );
  }

  OcrMaterialDetection _readMaterial(
    int index,
    int weightMg,
    String row,
    bool lineTypeBreakdown,
    RegExp types,
    RegExp names,
    RegExp hexes,
  ) {
    final type = types.firstMatch(row)?.group(1)?.toUpperCase();
    final name = names.firstMatch(row)?.group(1)?.toLowerCase();
    final hex = hexes.firstMatch(row)?.group(0)?.toUpperCase();
    return OcrMaterialDetection(
      toolIndex: index,
      weightMg: weightMg,
      materialType: type,
      colorName: name,
      colorHex: hex,
      confidenceBasisPoints: hex != null || name != null ? 9200 : 5500,
      provenance: lineTypeBreakdown
          ? 'creality preview total'
          : hex != null
          ? 'ocr hex text'
          : 'ocr weight only',
    );
  }

  String _normalizeNumbers(String text) {
    const arabic = '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹';
    return text
        .replaceAllMapped(RegExp('[٠-٩۰-۹]'), (match) {
          return (arabic.indexOf(match.group(0)!) % 10).toString();
        })
        .replaceAll('٫', '.')
        .replaceAllMapped(
          RegExp(r'(?<=\d)[ \t]*([.,])[ \t]*(?=\d)'),
          (match) => match.group(1)!,
        );
  }

  void _addWeight(List<int> weights, String? rawValue, {String? unit}) {
    final value = double.tryParse(rawValue?.replaceAll(',', '.') ?? '');
    final grams = switch (unit?.toLowerCase()) {
      'kg' => value == null ? null : value * 1000,
      'mg' => value == null ? null : value / 1000,
      _ => value,
    };
    if (grams != null && grams > 0 && grams < 100000) {
      weights.add((grams * 1000).round());
    }
  }

  int? _clockSeconds(String text) {
    final match = RegExp(r'\b(\d{1,3}):(\d{2}):(\d{2})\b').firstMatch(text);
    if (match == null) return null;
    final hours = int.parse(match.group(1)!);
    final minutes = int.parse(match.group(2)!);
    final seconds = int.parse(match.group(3)!);
    if (minutes > 59 || seconds > 59) return null;
    final duration = hours * 3600 + minutes * 60 + seconds;
    return duration > 0 ? duration : null;
  }

  int? _parseLabelledDuration(String text) {
    final clock = RegExp(
      r'\b(?:printing|print|estimated\s+printing)\s*time\s*[:=]?\s*(\d{1,3}:\d{2}:\d{2})\b',
      caseSensitive: false,
    ).firstMatch(text);
    final clockDuration = clock == null ? null : _clockSeconds(clock.group(1)!);
    if (clockDuration != null) return clockDuration;
    final match = RegExp(
      r'\b(?:printing|print|estimated\s+printing)\s*time\s*[:=]?\s*((?:\d+\s*h(?:ours?)?\s*)?(?:\d+\s*m(?:in(?:utes?)?)?\s*)?(?:\d+\s*s(?:ec(?:onds?)?)?)?)',
      caseSensitive: false,
    ).firstMatch(text);
    final value = match?.group(1);
    if (value == null || value.trim().isEmpty) return null;
    final parts = RegExp(r'(\d+)\s*([hms])', caseSensitive: false)
        .allMatches(value)
        .fold<int>(0, (total, part) {
          final amount = int.parse(part.group(1)!);
          switch (part.group(2)!.toLowerCase()) {
            case 'h':
              return total + amount * 3600;
            case 'm':
              return total + amount * 60;
            default:
              return total + amount;
          }
        });
    return parts > 0 ? parts : null;
  }

  int? _shortClockSeconds(String text) {
    final match = RegExp(r'(?<![:\d])\b(\d{1,3}):(\d{2})\b(?!:)')
        .firstMatch(text);
    if (match == null) return null;
    final hoursOrMinutes = int.parse(match.group(1)!);
    final minutesOrSeconds = int.parse(match.group(2)!);
    if (minutesOrSeconds > 59) return null;
    return hoursOrMinutes * 60 + minutesOrSeconds;
  }
}
