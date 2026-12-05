import 'package:filarithm/core/ocr/ocr_post_processor.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const processor = OcrPostProcessor();

  test('extracts slicer time and multiple weights', () {
    final result = processor.parse(
      'Print time 2h 15m 30s\nPink 45.2 g\nBlack 10,8 grams',
    );
    expect(result.durationSeconds, 8130);
    expect(result.weightsMg, [45200, 10800]);
    expect(result.needsConfirmation, isFalse);
  });

  test('supports clock duration and forces review when weight is absent', () {
    final result = processor.parse('Estimated 01:05:30');
    expect(result.durationSeconds, 3930);
    expect(result.weightsMg, isEmpty);
    expect(result.needsConfirmation, isTrue);
  });

  test('treats Creality line-type table as one total filament estimate', () {
    final result = processor.parse('''
G-code Preview
Printing Time:14h15m Filament WT:524.05 g
Filament Length:175.71 m Filament Cost:10.48
Line Type Time Percent Length Weight
Inner wall 2h36m 18.2% 39.59 m 118.09 g
Outer wall 3h3m 21.5% 42.24 m 125.97 g
Sparse infill 2h58m 20.8% 53.95 m 160.91 g
Support 1h4m 7.5% 11.68 m 34.85 g
''');

    expect(result.durationSeconds, 14 * 3600 + 15 * 60);
    expect(result.weightsMg, [524050]);
    expect(result.materials, hasLength(1));
    expect(result.materials.single.provenance, 'creality preview total');
  });

  test('detects split Creality line-type headings from OCR blocks', () {
    final result = processor.parse('''
Printing Time:14h15m
Filament WT:524.05 g
Line Type
Time Percent Length Weight
Inner wall 2h36m 18.2% 39.59 m 118.09 g
Outer wall 3h3m 21.5% 42.24 m 125.97 g
''');

    expect(result.weightsMg, [524050]);
  });

  test('prioritizes Creality headline over duplicated OCR table rows', () {
    final result = processor.parse('''
Printing Time:14h15m
Filament Wt524.05 g
Line Type Time Percent Length Weight
Inner wall 2h36m 18.2% 39.59 m 118.09 g
Outer wall 3h3m 21.5% 42.24 m 125.97 g
Travel 2h10m 15.2%
''');

    expect(result.durationSeconds, 14 * 3600 + 15 * 60);
    expect(result.durationProvenance, 'printing time headline');
    expect(result.weightsMg, [524050]);
  });

  test('recognizes Creality rows when OCR drops the line-type heading', () {
    const text = '''
Printing Time: 14h15m
Filament Wt: 524.05 g
Inner wall 118.09 g
Outer wall 125.97 g
Sparse infill 160.91 g
Support 34.85 g
''';

    final result = const OcrPostProcessor().parse(text);

    expect(result.weightsMg, [524050]);
    expect(result.materials.single.provenance, 'creality preview total');
  });

  test(
    'accepts the sparse-text Tesseract output from a Creality screenshot',
    () {
      final result = const OcrPostProcessor().parse('''
G-code Preview
Printing Time:14h15m
Filament Wt524,05 g
Filament Length:175.71 m Filament Cost:10.48
Line Type
Time Percent Length Weight
Inner wall 2h36m 18.2% 39.59 m 118.09 g
''');

      expect(result.durationSeconds, 14 * 3600 + 15 * 60);
      expect(result.weightsMg, [524050]);
    },
  );

  test('selectBest prefers a complete high-confidence camera pass', () {
    const weak = OcrEstimate(
      rawText: 'Printing Time 14h15m',
      durationSeconds: 51300,
      weightsMg: [],
      confidenceBasisPoints: 6500,
    );
    const strong = OcrEstimate(
      rawText: 'Printing Time 14h15m Filament Wt 524.05 g',
      durationSeconds: 51300,
      weightsMg: [524050],
      confidenceBasisPoints: 9200,
    );

    expect(const OcrPostProcessor().selectBest([weak, strong]), same(strong));
  });

  test('selectBest does not let a color-only pass beat measurements', () {
    const measurements = OcrEstimate(
      rawText: '14h15m 524.05 g',
      durationSeconds: 51300,
      weightsMg: [524050],
      confidenceBasisPoints: 6500,
    );
    const colorOnly = OcrEstimate(
      rawText: 'pink #FF00AA',
      durationSeconds: null,
      weightsMg: [],
      confidenceBasisPoints: 9000,
      materials: [
        OcrMaterialDetection(
          toolIndex: 0,
          weightMg: 0,
          confidenceBasisPoints: 9200,
          provenance: 'ocr hex text',
          colorHex: '#FF00AA',
        ),
      ],
    );

    expect(
      const OcrPostProcessor().selectBest([colorOnly, measurements]),
      same(measurements),
    );
  });
  test('prefers repeated measurements and flags conflicting digits', () {
    final wrong = processor.parse('Print time 14h15m\nPink 524.85 g');
    final right = processor.parse('Print time 14h15m\nPink 524.05 g');
    final repeated = processor.parse('Print time 14 h 15 m\nPink 524,05 g');
    final result = processor.selectBest([wrong, right, repeated]);
    expect(result.weightsMg, [524050]);
    expect(result.measurementsDisagree, isTrue);
    expect(result.needsConfirmation, isTrue);
  });

  test('keeps identical weights for two tools without adding OCR passes', () {
    final a = processor.parse('Print time 1h\nPink 25 g\nBlack 25 g');
    final b = processor.parse('Print time 1h\nPink 25.0 g\nBlack 25.0 g');
    expect(processor.selectBest([a, b]).weightsMg, [25000, 25000]);
  });

  test(
    'rejects Creality line times and weights without the total headline',
    () {
      final result = processor.parse('Inner wall 2h36m 118.09 g');
      expect(result.durationSeconds, isNull);
      expect(result.weightsMg, isEmpty);
    },
  );

  test('reads split labels and a clock without treating length as weight', () {
    final result = processor.parse('''
Printing Time: 14:15:00
Filament Wt:
524 . 05 g
Filament Length: 175.71 m
Line Type Time Weight
''');
    expect(result.durationSeconds, 51300);
    expect(result.weightsMg, [524050]);
    final length = processor.parse('Filament Length: 175.71 m');
    expect(length.weightsMg, isEmpty);
    expect(length.durationSeconds, isNull);
    expect(processor.parse('Filament Used: 175.71 m').weightsMg, isEmpty);
    expect(processor.parse('Print time 01:89:30').durationSeconds, isNull);
  });

  test('full-frame colors are suggestions and do not prefill a spool', () {
    final result = processor.parse(
      'Print time 1h\nFilament 25 g',
      sampledHexColors: ['#FF00AA'],
    );
    expect(result.materials.single.hasResolvedColor, isFalse);
    expect(result.sampledHexColors, ['#FF00AA']);
    expect(result.needsConfirmation, isTrue);
  });

  test('recovers complementary headline reads and requires review', () {
    final timeOnly = processor.parse(
      'Printing Time: 14h15m',
      lineTypeContext: true,
    );
    final weightOnly = processor.parse(
      'Filament Wt: 524.05 g',
      lineTypeContext: true,
    );
    final result = processor.selectBest([timeOnly, weightOnly]);
    expect(result.durationSeconds, 51300);
    expect(result.weightsMg, [524050]);
    expect(result.needsConfirmation, isTrue);

    final conflict = processor.parse(
      'Filament Wt: 524.85 g',
      lineTypeContext: true,
    );
    final unresolved = processor.selectBest([timeOnly, weightOnly, conflict]);
    expect(
      unresolved.weightsMg.isEmpty || unresolved.durationSeconds == null,
      isTrue,
    );
  });
  test('uses matching tool rows once and ignores the printed total', () {
    final estimate = processor.parse('''
Printing time: 02:15:00
Green is the current UI theme
Tool 1 Pink PLA 25 g
Tool 2 Black PETG 25 g
Total filament: 50 g
''');
    expect(estimate.weightsMg, [25000, 25000]);
    expect(estimate.materials.map((item) => item.colorName), ['pink', 'black']);
    expect(estimate.materials.map((item) => item.materialType), [
      'PLA',
      'PETG',
    ]);
    expect(estimate.measurementsDisagree, isFalse);
  });

  test('falls back to the single total if detail rows do not add up', () {
    final estimate = processor.parse('''
Print time 2h15m
Tool 1 Pink PLA 250 g
Tool 2 Black PETG 25 g
Total: 50 g
''');
    expect(estimate.weightsMg, [50000]);
    expect(estimate.materials.single.hasResolvedColor, isFalse);
    expect(estimate.measurementsDisagree, isTrue);
    expect(estimate.needsConfirmation, isTrue);
  });

  test('reads localized digits and an explicit kilogram unit', () {
    final estimate = processor.parse('Print time ٢h١٥m\nPink ۰٫۵۲۴۰۵ kg');
    expect(estimate.durationSeconds, 8100);
    expect(estimate.weightsMg, [524050]);
    expect(estimate.materials.single.colorName, 'pink');
  });
}
