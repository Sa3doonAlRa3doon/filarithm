import 'dart:io';

import 'package:camera/camera.dart';
import 'package:filarithm/core/ocr/offline_ocr_service.dart';
import 'package:filarithm/features/scanner/scanner_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Offline OCR reads a low-contrast slicer camera JPEG', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final cache = await getTemporaryDirectory();
      final folder = await cache.createTemp('camera_fixture_');
      try {
        final frame = image.Image(width: 1180, height: 620);
        image.fill(frame, color: image.ColorRgb8(59, 62, 68));
        final lines = [
          'G-code Preview',
          'Printing Time: 14h15m',
          'Filament Wt: 524.05 g',
          'Line Type    Time    Percent    Length    Weight',
          'Inner wall  2h36m  18.2%  39.59 m  118.09 g',
        ];
        for (var index = 0; index < lines.length; index++) {
          image.drawString(
            frame,
            lines[index],
            x: 45,
            y: 45 + index * 95,
            font: image.arial48,
            color: image.ColorRgb8(184, 184, 184),
          );
        }
        final jpeg = File(path.join(folder.path, 'capture.jpg'));
        await jpeg.writeAsBytes(image.encodeJpg(frame, quality: 72));
        final scanner = OfflineOcrService(
          temporaryDirectoryProvider: () async => folder,
        );
        final result = await scanner.scan(jpeg.path);
        expect(result.durationSeconds, 51300, reason: result.rawText);
        expect(result.weightsMg, [524050], reason: result.rawText);
        expect(result.isLineTypeBreakdown, isTrue);
        expect(await folder.list().map((file) => file.path).toList(), [
          jpeg.path,
        ]);
      } finally {
        await folder.delete(recursive: true);
      }
    });
  }, skip: !(Platform.isAndroid || Platform.isWindows || Platform.isLinux));

  testWidgets(
    'Scanner opens the Android camera and reviews a capture',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: ScannerPage())),
      );
      final capture = find.text('Capture result', skipOffstage: false);
      final list = find.byType(Scrollable).first;
      final preview = find.byType(CameraPreview);
      final initDeadline = DateTime.now().add(const Duration(seconds: 15));
      while (preview.evaluate().isEmpty &&
          DateTime.now().isBefore(initDeadline)) {
        await tester.pump(const Duration(milliseconds: 150));
      }
      expect(preview, findsOneWidget);
      await tester.scrollUntilVisible(
        capture.hitTestable(),
        120,
        scrollable: list,
      );
      await tester.pumpAndSettle();
      expect(capture.hitTestable(), findsOneWidget);
      await tester.tap(capture.hitTestable());
      final result = find.text('Confirm detected values', skipOffstage: false);
      final deadline = DateTime.now().add(const Duration(seconds: 30));
      while (result.evaluate().isEmpty && DateTime.now().isBefore(deadline)) {
        await tester.pump(const Duration(milliseconds: 120));
        await tester.drag(list, const Offset(0, -180));
      }
      expect(result, findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
    skip:
        !Platform.isAndroid ||
        !const bool.fromEnvironment('FILARITHM_CAMERA_SMOKE'),
  );
}
