import 'dart:io';

import 'package:filarithm/core/ocr/offline_ocr_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final hasTesseract =
      Platform.isLinux ||
      (Platform.isWindows &&
          (Platform.environment.containsKey('FILARITHM_TESSERACT_PATH') ||
              File(r'C:\Program Files\Tesseract-OCR\tesseract.exe')
                  .existsSync()));
  final screenshot = Platform.environment['FILARITHM_CREALITY_OCR_FIXTURE'];
  test(
    'Tesseract reads slicer values across the preprocessing image matrix',
    () async {
      final temporaryDirectory = await Directory.systemTemp.createTemp(
        'filarithm_ocr_matrix_',
      );
      addTearDown(() => temporaryDirectory.delete(recursive: true));
      final service = OfflineOcrService(
        temporaryDirectoryProvider: () async => temporaryDirectory,
      );
      final cases = <_OcrMatrixCase>[
        _OcrMatrixCase('light', _fixture()),
        _OcrMatrixCase('dark', _fixture(dark: true)),
        _OcrMatrixCase(
          'rotation',
          image.copyRotate(_fixture(), angle: 90),
          options: const OcrPreprocessOptions(rotationDegrees: -90),
        ),
        _OcrMatrixCase('glare', _fixture(glare: true)),
        _OcrMatrixCase('resolution', image.copyResize(_fixture(), width: 720)),
        _OcrMatrixCase('ui-scale', image.copyResize(_fixture(), width: 1440)),
        _OcrMatrixCase('defocus', image.gaussianBlur(_fixture(), radius: 2)),
        _OcrMatrixCase(
          'cropped',
          _fixture(),
          options: const OcrPreprocessOptions(cropRight: 0.32, cropTop: 0.08),
        ),
      ];

      for (final fixture in cases) {
        final source = File(
          '${temporaryDirectory.path}${Platform.pathSeparator}${fixture.name}.png',
        );
        await source.writeAsBytes(image.encodePng(fixture.source));
        final parsed = await service.scan(
          source.path,
          options: fixture.options,
        );
        expect(parsed.durationSeconds, 8130, reason: parsed.rawText);
        expect(parsed.weightsMg, [45200], reason: parsed.rawText);
      }
    },
    skip: !hasTesseract
        ? 'Install Tesseract to run the production OCR image matrix.'
        : false,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'reads the supplied Creality screenshot exactly',
    () async {
      final temporary = await Directory.systemTemp.createTemp(
        'filarithm_real_ocr_',
      );
      addTearDown(() => temporary.delete(recursive: true));
      final service = OfflineOcrService(
        temporaryDirectoryProvider: () async => temporary,
      );
      final estimate = await service.scan(screenshot!);
      expect(estimate.durationSeconds, 51300, reason: estimate.rawText);
      expect(estimate.weightsMg, [524050], reason: estimate.rawText);
      expect(await temporary.list().toList(), isEmpty);
    },
    skip: hasTesseract && screenshot != null
        ? false
        : 'Set the local screenshot fixture path.',
  );

  test(
    'cleans up its temporary directory when an image cannot decode',
    () async {
      final temporary = await Directory.systemTemp.createTemp(
        'filarithm_invalid_ocr_',
      );
      addTearDown(() => temporary.delete(recursive: true));
      final invalid = await File.fromUri(temporary.uri.resolve('invalid.png'))
          .writeAsString('not an image');
      final service = OfflineOcrService(
        temporaryDirectoryProvider: () async => temporary,
      );
      await expectLater(service.scan(invalid.path), throwsFormatException);
      expect(await temporary.list().map((entry) => entry.path).toList(), [
        invalid.path,
      ]);
    },
    skip: !(Platform.isWindows || Platform.isLinux),
  );
}

image.Image _fixture({bool dark = false, bool glare = false}) {
  final background = dark
      ? image.ColorRgb8(30, 34, 40)
      : image.ColorRgb8(250, 250, 250);
  final foreground = dark
      ? image.ColorRgb8(245, 245, 245)
      : image.ColorRgb8(20, 20, 20);
  final canvas = image.Image(width: 1100, height: 360);
  image.fill(canvas, color: background);
  image.drawString(
    canvas,
    'Print time 2h 15m 30s',
    font: image.arial48,
    x: 55,
    y: 65,
    color: foreground,
  );
  image.drawString(
    canvas,
    'Filament 45.2 g',
    font: image.arial48,
    x: 55,
    y: 175,
    color: foreground,
  );
  if (glare) {
    image.fillRect(
      canvas,
      x1: 850,
      y1: 0,
      x2: 1099,
      y2: 359,
      color: image.ColorRgba8(255, 255, 255, 205),
      alphaBlend: true,
    );
  }
  return canvas;
}

class _OcrMatrixCase {
  const _OcrMatrixCase(
    this.name,
    this.source, {
    this.options = const OcrPreprocessOptions(),
  });

  final String name;
  final image.Image source;
  final OcrPreprocessOptions options;
}
