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
  });

  final String rawText;
  final int? durationSeconds;
  final List<int> weightsMg;
  final int confidenceBasisPoints;
  final List<OcrMaterialDetection> materials;
  final String? durationProvenance;
  final List<String> sampledHexColors;

  bool get needsConfirmation =>
      durationSeconds == null ||
      weightsMg.isEmpty ||
      materials.any((material) => !material.hasResolvedColor) ||
      confidenceBasisPoints < 9000;
}

class OcrPostProcessor {
  const OcrPostProcessor();

  OcrEstimate parse(String text, {List<String> sampledHexColors = const []}) {
    // Creality Print's Preview contains a total filament row followed by a
    // Line Type table.  The table values are material-use contributions, not
    // separate spools.  Treating every row as a tool would double-count the
    // quote, so detect that layout and prefer its single total.
    final normalizedText = text.replaceAllMapped(
      RegExp(r'(?<=\d)\s+([.,])\s*(?=\d)'),
      (match) => match.group(1)!,
    );
    final lines = normalizedText.split(RegExp(r'\r?\n'));
    final withUnits = RegExp(
      r'(\d+(?:[.,]\d+)?)\s*(?:g|gram|grams)\b',
      caseSensitive: false,
    );
    final labelledWithoutUnits = RegExp(
      r'\b(?:filament|weight|mass|material)\b[^\r\n\d]{0,24}(\d+(?:[.,]\d+)?)',
      caseSensitive: false,
    );
    final lowerLines = lines.map((line) => line.toLowerCase()).toList();
    final hasCrealityLineTypeRows = RegExp(
      r'\b(?:inner\s+wall|outer\s+wall|overhang\s+wall|sparse\s+infill|internal\s+solid\s+infill|top\s+surface|bottom\s+surface|support(?:\s+interface)?|internal\s+bridge|gap\s+infill|travel|retract|unretract)\b',
      caseSensitive: false,
    ).hasMatch(normalizedText);
    final isLineTypeBreakdown =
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
      r'\b(?:filament\s*(?:wt|weight|used|total)|total\s+filament|material\s+weight)[^\r\n\d]{0,32}(\d+(?:[.,]\d+)?)\s*(?:g|gram|grams)?\b',
      caseSensitive: false,
    );
    final weights = <int>[];
    if (isLineTypeBreakdown) {
      final total = totalWeightPattern.firstMatch(normalizedText);
      if (total != null) _addWeight(weights, total.group(1));
    } else {
      for (final row in lines) {
        final matches = withUnits.allMatches(row).toList();
        if (matches.isNotEmpty) {
          for (final match in matches) {
            _addWeight(weights, match.group(1));
          }
        } else {
          final match = labelledWithoutUnits.firstMatch(row);
          if (match != null) _addWeight(weights, match.group(1));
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
    final human = RegExp(
      r'(?:(\d+)\s*h(?:ours?)?)?\s*(?:(\d+)\s*m(?:in(?:utes?)?)?)?\s*(?:(\d+)\s*s(?:ec(?:onds?)?)?)?',
      caseSensitive: false,
    ).allMatches(text).where((match) => match.group(0)!.trim().isNotEmpty);
    for (final match in human) {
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
    if (duration == null) {
      duration = _clockSeconds(text);
      if (duration != null) durationProvenance = 'HH:MM:SS';
    }
    if (duration == null) {
      duration = _shortClockSeconds(text);
      if (duration != null) durationProvenance = 'HH:MM';
    }

    final materialTypes = RegExp(
      r'\b(PLA\+?|PETG|ABS|ASA|TPU|TPE|PA(?:6|12)?|NYLON|PC|PVA|HIPS)\b',
      caseSensitive: false,
    ).allMatches(text).map((match) => match.group(1)!.toUpperCase()).toList();
    final colorNames = RegExp(
      r'\b(black|white|red|green|blue|yellow|orange|purple|violet|pink|magenta|cyan|teal|brown|grey|gray|silver|gold|beige|natural|transparent|clear)\b',
      caseSensitive: false,
    ).allMatches(text).map((match) => match.group(1)!.toLowerCase()).toList();
    final textHexColors = RegExp(r'#[0-9a-fA-F]{6}\b')
        .allMatches(text)
        .map((match) => match.group(0)!.toUpperCase())
        .toList();
    // Line-type swatches describe wall/infill categories, not filament
    // colors.  Do not silently assign one of those UI colors to the spool.
    final allHexColors = isLineTypeBreakdown
        ? textHexColors
        : [...textHexColors, ...sampledHexColors];
    final materials = <OcrMaterialDetection>[
      for (var index = 0; index < weights.length; index++)
        OcrMaterialDetection(
          toolIndex: index,
          weightMg: weights[index],
          materialType: index < materialTypes.length
              ? materialTypes[index]
              : null,
          colorName: index < colorNames.length ? colorNames[index] : null,
          colorHex: index < allHexColors.length ? allHexColors[index] : null,
          confidenceBasisPoints:
              index < textHexColors.length || index < colorNames.length
              ? 9200
              : index < allHexColors.length
              ? 7000
              : 5500,
          provenance: index < textHexColors.length
              ? 'ocr hex text'
              : index < allHexColors.length
              ? 'sampled image swatch'
              : isLineTypeBreakdown && weights.length == 1
              ? 'creality preview total'
              : 'ocr weight only',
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
      sampledHexColors: List.unmodifiable(sampledHexColors),
    );
  }

  void _addWeight(List<int> weights, String? rawValue) {
    final grams = double.tryParse(rawValue?.replaceAll(',', '.') ?? '');
    if (grams != null && grams >= 0 && grams < 100000) {
      weights.add((grams * 1000).round());
    }
  }

  int? _clockSeconds(String text) {
    final match = RegExp(r'\b(\d{1,3}):(\d{2}):(\d{2})\b').firstMatch(text);
    if (match == null) return null;
    return int.parse(match.group(1)!) * 3600 +
        int.parse(match.group(2)!) * 60 +
        int.parse(match.group(3)!);
  }

  int? _parseLabelledDuration(String text) {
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
    final match = RegExp(r'\b(\d{1,3}):(\d{2})\b').firstMatch(text);
    if (match == null) return null;
    final hoursOrMinutes = int.parse(match.group(1)!);
    final minutesOrSeconds = int.parse(match.group(2)!);
    if (minutesOrSeconds > 59) return null;
    return hoursOrMinutes * 60 + minutesOrSeconds;
  }
}
