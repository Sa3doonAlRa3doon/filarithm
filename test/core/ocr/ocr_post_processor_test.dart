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
}
