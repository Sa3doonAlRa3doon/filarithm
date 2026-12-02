import 'dart:io';

import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image/image.dart' as image;
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:flutter/services.dart';

class OcrPreprocessOptions {
  const OcrPreprocessOptions({
    this.rotationDegrees = 0,
    this.cropLeft = 0,
    this.cropTop = 0,
    this.cropRight = 0,
    this.cropBottom = 0,
    this.perspectiveTopInset = 0,
    this.maxWidth = 2200,
    this.contrast = 1.25,
  });

  final double rotationDegrees;
  final double cropLeft;
  final double cropTop;
  final double cropRight;
  final double cropBottom;
  final double perspectiveTopInset;
  final int maxWidth;
  final double contrast;
}

class OfflineOcrResult {
  const OfflineOcrResult({required this.text, required this.sampledHexColors});

  final String text;
  final List<String> sampledHexColors;
}

class OfflineOcrService {
  const OfflineOcrService({this.temporaryDirectoryProvider});

  /// Injectable so the preprocessing pipeline can be exercised without a
  /// platform-channel implementation in deterministic desktop tests.
  final Future<Directory> Function()? temporaryDirectoryProvider;

  String get engineName => Platform.isAndroid
      ? 'Google ML Kit (offline)'
      : 'Tesseract OCR (offline)';

  Future<String> recognize(
    String inputPath, {
    OcrPreprocessOptions options = const OcrPreprocessOptions(),
  }) async => (await recognizeDetailed(inputPath, options: options)).text;

  Future<OfflineOcrResult> recognizeDetailed(
    String inputPath, {
    OcrPreprocessOptions options = const OcrPreprocessOptions(),
  }) async {
    if (!Platform.isAndroid && !Platform.isLinux && !Platform.isWindows) {
      throw UnsupportedError(
        'Offline OCR is available on Android, Ubuntu Linux, and Windows.',
      );
    }
    final prepared = await _prepare(inputPath, options);
    final headline = await _prepareHeadlineRegion(inputPath, options);
    try {
      final fullText = await _recognizePrepared(prepared.file.path);
      // Slicer preview headlines are often much smaller than the line-type
      // table.  A dedicated enlarged pass prevents OCR from returning only
      // the table rows (which are not separate filament spools).
      final headlineText = await _recognizePrepared(headline.file.path);
      return OfflineOcrResult(
        text: '$headlineText\n$fullText',
        sampledHexColors: prepared.sampledHexColors,
      );
    } finally {
      if (await prepared.file.exists()) await prepared.file.delete();
      if (await headline.file.exists()) await headline.file.delete();
    }
  }

  Future<String> _mlKit(String inputPath) async {
    final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
    try {
      final result = await recognizer.processImage(
        InputImage.fromFilePath(inputPath),
      );
      return result.text;
    } finally {
      await recognizer.close();
    }
  }

  Future<String> _windowsNativeOcr(String inputPath) async {
    final bytes = await File(inputPath).readAsBytes();
    final text = await const MethodChannel('filarithm/windows_ocr')
        .invokeMethod<String>('recognize', {'png': bytes});
    if (text == null) {
      throw const FormatException('Windows OCR returned no text.');
    }
    return text;
  }

  Future<String> _recognizePrepared(String inputPath) async {
    if (Platform.isAndroid) return _mlKit(inputPath);
    if (Platform.isWindows) {
      try {
        final nativeText = await _windowsNativeOcr(inputPath);
        if (nativeText.trim().isNotEmpty) {
          // Native Windows OCR is fast, while the Tesseract sparse-text pass
          // is better at small slicer headlines. Combine both when Tesseract
          // is installed, but keep native OCR as a safe fallback.
          try {
            final fallbackText = await _tesseract(inputPath);
            return '$nativeText\n$fallbackText';
          } catch (_) {
            return nativeText;
          }
        }
      } on MissingPluginException {
        // Older Windows builds fall back to Tesseract below.
      } on PlatformException {
        // A missing Windows OCR language pack falls back to Tesseract.
      }
    }
    return _tesseract(inputPath);
  }

  Future<String> _tesseract(String inputPath) async {
    final executable = await _tesseractExecutable();
    final outputs = <String>[];
    for (final pageSegmentationMode in [6, 11]) {
      late final ProcessResult result;
      try {
        result = await Process.run(executable, [
          inputPath,
          'stdout',
          '-l',
          'eng',
          '--psm',
          '$pageSegmentationMode',
        ]);
      } on ProcessException catch (error) {
        throw StateError(
          Platform.isWindows
              ? 'Windows OCR needs Tesseract. Install it, add tesseract.exe to PATH, or set FILARITHM_TESSERACT_PATH. (${error.message})'
              : 'Ubuntu OCR needs the tesseract-ocr package. (${error.message})',
        );
      }
      if (result.exitCode != 0) {
        throw ProcessException(
          executable,
          const [],
          result.stderr.toString().trim(),
          result.exitCode,
        );
      }
      final text = result.stdout.toString().trim();
      if (text.isNotEmpty) outputs.add(text);
    }
    return outputs.join('\n');
  }

  Future<String> _tesseractExecutable() async {
    final configured = Platform.environment['FILARITHM_TESSERACT_PATH'];
    if (configured != null && configured.trim().isNotEmpty) {
      return configured.trim();
    }
    if (!Platform.isWindows) return 'tesseract';

    const candidates = [
      r'C:\Program Files\Tesseract-OCR\tesseract.exe',
      r'C:\Program Files (x86)\Tesseract-OCR\tesseract.exe',
    ];
    for (final candidate in candidates) {
      if (await File(candidate).exists()) return candidate;
    }
    return 'tesseract.exe';
  }

  Future<_PreparedOcrImage> _prepare(
    String inputPath,
    OcrPreprocessOptions options,
  ) async {
    return _prepareImage(
      inputPath,
      options,
      regionTop: 0,
      regionHeight: 1,
      upscaleForOcr: false,
    );
  }

  Future<_PreparedOcrImage> _prepareHeadlineRegion(
    String inputPath,
    OcrPreprocessOptions options,
  ) async {
    // In the supported slicers the preview headline sits above the line-type
    // table.  The generous band also covers camera captures with slight
    // perspective or window scaling differences.
    return _prepareImage(
      inputPath,
      options,
      regionTop: 0.12,
      regionHeight: 0.32,
      upscaleForOcr: true,
      sampleColors: false,
    );
  }

  Future<_PreparedOcrImage> _prepareImage(
    String inputPath,
    OcrPreprocessOptions options, {
    required double regionTop,
    required double regionHeight,
    required bool upscaleForOcr,
    bool sampleColors = true,
  }) async {
    final source = await File(inputPath).readAsBytes();
    final decoded = image.decodeImage(source);
    if (decoded == null) {
      throw const FormatException('The selected image could not be decoded.');
    }
    var working = image.bakeOrientation(decoded);
    if (options.rotationDegrees != 0) {
      working = image.copyRotate(
        working,
        angle: options.rotationDegrees,
        interpolation: image.Interpolation.cubic,
      );
    }
    if (regionTop != 0 || regionHeight != 1) {
      final top = (working.height * regionTop.clamp(0.0, 1.0)).round();
      final height = (working.height * regionHeight.clamp(0.05, 1.0)).round();
      working = image.copyCrop(
        working,
        x: 0,
        y: top,
        width: working.width,
        height: height.clamp(1, working.height - top),
      );
    }
    final left = (working.width * options.cropLeft.clamp(0.0, 0.45)).round();
    final top = (working.height * options.cropTop.clamp(0.0, 0.45)).round();
    final right = (working.width * options.cropRight.clamp(0.0, 0.45)).round();
    final bottom = (working.height * options.cropBottom.clamp(0.0, 0.45))
        .round();
    if (left + right < working.width - 2 &&
        top + bottom < working.height - 2 &&
        (left + top + right + bottom > 0)) {
      working = image.copyCrop(
        working,
        x: left,
        y: top,
        width: working.width - left - right,
        height: working.height - top - bottom,
      );
    }
    final inset = options.perspectiveTopInset.clamp(-0.4, 0.4);
    if (inset != 0) {
      final pixels = (working.width * inset.abs()).round();
      working = image.copyRectify(
        working,
        topLeft: image.Point(inset > 0 ? pixels : 0, 0),
        topRight: image.Point(
          inset < 0 ? working.width - 1 - pixels : working.width - 1,
          0,
        ),
        bottomLeft: image.Point(0, working.height - 1),
        bottomRight: image.Point(working.width - 1, working.height - 1),
        interpolation: image.Interpolation.linear,
      );
    }
    if (upscaleForOcr && working.width < 1800) {
      working = image.copyResize(
        working,
        width: 1800,
        interpolation: image.Interpolation.cubic,
      );
    } else if (options.maxWidth > 0 && working.width > options.maxWidth) {
      working = image.copyResize(
        working,
        width: options.maxWidth,
        interpolation: image.Interpolation.cubic,
      );
    }
    final sampledHexColors = sampleColors
        ? _sampleSwatches(working)
        : const <String>[];
    final normalized = image.adjustColor(
      image.grayscale(working),
      contrast: options.contrast,
    );
    final directory =
        await (temporaryDirectoryProvider?.call() ?? getTemporaryDirectory());
    final normalizedFile = File(
      path.join(
        directory.path,
        'filarithm_ocr_${DateTime.now().microsecondsSinceEpoch}.png',
      ),
    );
    await normalizedFile.writeAsBytes(image.encodePng(normalized), flush: true);
    return _PreparedOcrImage(normalizedFile, sampledHexColors);
  }

  List<String> _sampleSwatches(image.Image source) {
    final preview = image.copyResize(
      source,
      width: 64,
      height: 64,
      interpolation: image.Interpolation.average,
    );
    final buckets = <int, int>{};
    for (final pixel in preview) {
      final red = pixel.r.toInt();
      final green = pixel.g.toInt();
      final blue = pixel.b.toInt();
      final maximum = [red, green, blue].reduce((a, b) => a > b ? a : b);
      final minimum = [red, green, blue].reduce((a, b) => a < b ? a : b);
      if (maximum - minimum < 32 || maximum < 40 || minimum > 235) continue;
      final key = ((red ~/ 32) << 6) | ((green ~/ 32) << 3) | (blue ~/ 32);
      buckets[key] = (buckets[key] ?? 0) + 1;
    }
    final ranked = buckets.entries.toList()
      ..sort((left, right) => right.value.compareTo(left.value));
    return [for (final entry in ranked.take(8)) _bucketHex(entry.key)];
  }

  String _bucketHex(int key) {
    final red = ((key >> 6) & 7) * 32 + 16;
    final green = ((key >> 3) & 7) * 32 + 16;
    final blue = (key & 7) * 32 + 16;
    final rgb = (red << 16) | (green << 8) | blue;
    return '#${rgb.toRadixString(16).padLeft(6, '0').toUpperCase()}';
  }
}

class _PreparedOcrImage {
  const _PreparedOcrImage(this.file, this.sampledHexColors);

  final File file;
  final List<String> sampledHexColors;
}
