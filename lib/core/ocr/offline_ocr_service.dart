import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image/image.dart' as image;
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:flutter/services.dart';

import 'ocr_post_processor.dart';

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

class OfflineOcrService {
  const OfflineOcrService({this.temporaryDirectoryProvider});

  /// Injectable so the preprocessing pipeline can be exercised without a
  /// platform-channel implementation in deterministic desktop tests.
  final Future<Directory> Function()? temporaryDirectoryProvider;

  String get engineName => Platform.isAndroid
      ? 'Google ML Kit (offline)'
      : 'Tesseract OCR (offline)';

  Future<OcrEstimate> scan(
    String inputPath, {
    OcrPreprocessOptions options = const OcrPreprocessOptions(),
    bool accuracyBoost = true,
  }) async {
    if (!Platform.isAndroid && !Platform.isLinux && !Platform.isWindows) {
      throw UnsupportedError(
        'Offline OCR is available on Android, Ubuntu Linux, and Windows.',
      );
    }
    final directory =
        await (temporaryDirectoryProvider?.call() ?? getTemporaryDirectory());
    final session = await directory.createTemp('filarithm_ocr_');
    try {
      final prepared = await compute(_prepareImages, (
        inputPath,
        session.path,
        options,
        accuracyBoost,
      ));
      final readings = <({String text, bool isHeadline})>[];
      Object? firstError;
      for (final entry in prepared.files.entries) {
        try {
          final texts = await _recognizePrepared(entry.key);
          readings.addAll(
            texts
                .where((text) => text.trim().isNotEmpty)
                .map((text) => (text: text, isHeadline: entry.value)),
          );
        } catch (error) {
          firstError ??= error;
        }
      }
      const processor = OcrPostProcessor();
      if (readings.isEmpty && firstError != null) throw firstError;
      if (readings.isEmpty) return processor.parse('');
      final estimates = [
        for (final reading in readings)
          processor.parse(
            reading.text,
            sampledHexColors: prepared.sampledHexColors,
          ),
      ];
      if (estimates.any((estimate) => estimate.isLineTypeBreakdown)) {
        return processor.selectBest([
          for (final reading in readings)
            processor.parse(reading.text, lineTypeContext: true),
        ]);
      }
      // Cropping down to the headline can cut off valid per-tool rows.
      final hasFullMultiToolReading = Iterable<int>.generate(readings.length)
          .any(
            (index) =>
                !readings[index].isHeadline &&
                estimates[index].weightsMg.length > 1,
          );
      return processor.selectBest([
        for (var index = 0; index < readings.length; index++)
          if (!hasFullMultiToolReading || !readings[index].isHeadline)
            estimates[index],
      ]);
    } finally {
      await session.delete(recursive: true);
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

  Future<List<String>> _recognizePrepared(String inputPath) async {
    if (Platform.isAndroid) return [await _mlKit(inputPath)];
    if (Platform.isWindows) {
      try {
        final nativeText = await _windowsNativeOcr(inputPath);
        if (nativeText.trim().isNotEmpty) {
          // Native Windows OCR is fast, while the Tesseract sparse-text pass
          // is better at small slicer headlines. Combine both when Tesseract
          // is installed, but keep native OCR as a safe fallback.
          try {
            final fallbackText = await _tesseract(inputPath);
            return [nativeText, ...fallbackText];
          } catch (_) {
            return [nativeText];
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

  Future<List<String>> _tesseract(String inputPath) async {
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
    return outputs;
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

  static Future<_PreparedOcrImages> _prepareImages(
    (String, String, OcrPreprocessOptions, bool) request,
  ) async {
    final (inputPath, directory, options, accuracyBoost) = request;
    final input = File(inputPath);
    if (await input.length() > 40 * 1024 * 1024) {
      throw const FormatException('Choose an image smaller than 40 MB.');
    }
    final source = await input.readAsBytes();
    final decoder = image.findDecoderForData(source);
    final info = decoder?.startDecode(source);
    if (info != null && info.width * info.height > 24000000) {
      throw const FormatException(
        'Choose an image smaller than 24 megapixels.',
      );
    }
    final decoded = decoder?.decodeFrame(0);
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
    final sampledHexColors = _sampleSwatches(working);
    final limit = options.maxWidth.clamp(1200, 2800);
    final largestSide = working.width > working.height
        ? working.width
        : working.height;
    if (largestSide > limit) {
      working = image.copyResize(
        working,
        width: working.width >= working.height ? limit : null,
        height: working.height > working.width ? limit : null,
        interpolation: image.Interpolation.cubic,
      );
    }
    final gray = image.grayscale(working);
    final files = <String, bool>{};

    Future<void> writePass(
      String name,
      image.Image pixels, {
      bool headline = false,
    }) async {
      final output = File(path.join(directory, '$name.png'));
      await output.writeAsBytes(image.encodePng(pixels, level: 1));
      files[output.path] = headline;
    }

    await writePass(
      'standard',
      image.adjustColor(image.Image.from(gray), contrast: options.contrast),
    );
    if (accuracyBoost) {
      // Apply the user's geometric corrections before enlarging the headline.
      final headline = image.copyCrop(
        gray,
        x: 0,
        y: 0,
        width: gray.width,
        height: (gray.height * 0.52).ceil(),
      );
      final headlineWidth = (gray.width * 1.6).round().clamp(gray.width, 2800);
      final enlarged = image.copyResize(
        headline,
        width: headlineWidth,
        interpolation: image.Interpolation.cubic,
      );
      await writePass(
        'headline',
        image.adjustColor(enlarged, contrast: options.contrast),
        headline: true,
      );
      final sharpened = image.convolution(
        image.Image.from(gray),
        filter: const [0, -0.35, 0, -0.35, 2.4, -0.35, 0, -0.35, 0],
      );
      await writePass(
        'sharpened',
        image.adjustColor(sharpened, contrast: 1.45),
      );
      await writePass('low-contrast', gray);
    }
    return _PreparedOcrImages(files, sampledHexColors);
  }

  static List<String> _sampleSwatches(image.Image source) {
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

  static String _bucketHex(int key) {
    final red = ((key >> 6) & 7) * 32 + 16;
    final green = ((key >> 3) & 7) * 32 + 16;
    final blue = (key & 7) * 32 + 16;
    final rgb = (red << 16) | (green << 8) | blue;
    return '#${rgb.toRadixString(16).padLeft(6, '0').toUpperCase()}';
  }
}

class _PreparedOcrImages {
  const _PreparedOcrImages(this.files, this.sampledHexColors);

  final Map<String, bool> files;
  final List<String> sampledHexColors;
}
