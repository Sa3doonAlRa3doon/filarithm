import 'package:drift/native.dart';
import 'package:filarithm/core/database/app_database.dart';
import 'package:filarithm/features/scanner/scanner_page.dart';
import 'package:filarithm/features/scanner/windows_region_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets(
    'screen region selects exact source pixels from a scaled preview',
    (tester) async {
      final bytes = image.encodePng(image.Image(width: 800, height: 400));
      Rect? selected;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  selected = await showDialog<Rect>(
                    context: context,
                    builder: (_) => WindowsRegionPicker(
                      bytes: bytes,
                      pixelWidth: 800,
                      pixelHeight: 400,
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      final scan = find.widgetWithText(FilledButton, 'Scan selection');
      expect(tester.widget<FilledButton>(scan).onPressed, isNull);
      final preview = tester.getRect(
        find.byKey(const ValueKey('screen-region-preview')),
      );
      final start =
          preview.topLeft + Offset(preview.width * .75, preview.height * .75);
      await tester.dragFrom(
        start,
        Offset(-preview.width * .5, -preview.height * .5),
      );
      await tester.pumpAndSettle();
      await tester.tap(scan);
      await tester.pumpAndSettle();
      expect(selected!.left, closeTo(200, 1));
      expect(selected!.top, closeTo(100, 1));
      expect(selected!.right, closeTo(600, 1));
      expect(selected!.bottom, closeTo(300, 1));
    },
  );

  for (final width in [360.0, 1280.0]) {
    testWidgets('manual scanner estimate and edits work at $width pixels', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(Size(width, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      String? copied;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              copied = (call.arguments as Map)['text'] as String;
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null),
      );

      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: ScannerPage())),
      );
      await _tap(tester, 'Enter manually');
      await _enter(tester, 'Print time per plate', '1h');
      await _enter(tester, 'Units per plate', '4');
      await _enter(tester, 'Print runs', '2');
      await _enter(tester, 'Filament weight', '30,0');
      await _tap(tester, 'Calculate price');
      await _show(tester, find.text('26.11 AED'));
      expect(find.textContaining('8 units'), findsOneWidget);

      await _tap(tester, 'Copy estimate');
      expect(copied, contains('26.11 AED'));
      expect(copied, contains('2h 00m'));

      await _enter(tester, 'Print time per plate', '00:65:00');
      await _tap(tester, 'Calculate price');
      expect(find.text('26.11 AED'), findsNothing);
      expect(find.textContaining('Enter a valid print time'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a saved 750 g material uses its correct per-kg price', (
    tester,
  ) async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    await tester.runAsync(() async {
      await database
          .into(database.materialProfiles)
          .insert(
            MaterialProfilesCompanion.insert(
              id: 'pink',
              name: 'Pink PETG',
              materialType: 'PETG',
              colorHex: '#EF70A0',
              spoolPriceMicros: 75000000,
              nominalMassMg: 750000,
            ),
          );
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ScannerPage(database: database)),
      ),
    );
    await _tap(tester, 'Enter manually');
    await _enter(tester, 'Print time per plate', '30m');
    await _enter(tester, 'Filament weight', '50');
    await _tap(tester, 'Use saved material');
    await tester.runAsync(() async {
      for (
        var i = 0;
        i < 20 && find.text('Pink PETG · 100 AED/kg').evaluate().isEmpty;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
    });
    await tester.tap(find.text('Pink PETG · 100 AED/kg'));
    await tester.pumpAndSettle();
    await _tap(tester, 'Calculate price');
    await _show(tester, find.text('Material AED 5.00'));
    expect(tester.takeException(), isNull);
  });
}

Future<void> _tap(WidgetTester tester, String label) async {
  final target = find.text(label);
  await _show(tester, target);
  await tester.tap(target.hitTestable());
  await tester.pumpAndSettle();
}

Future<void> _enter(WidgetTester tester, String label, String value) async {
  final target = find.widgetWithText(TextField, label);
  await _show(tester, target);
  await tester.enterText(target, value);
  await tester.pumpAndSettle();
}

Future<void> _show(WidgetTester tester, Finder target) async {
  final list = find.byType(Scrollable).first;
  if (target.evaluate().isEmpty) {
    final position = tester.state<ScrollableState>(list).position;
    position.jumpTo(position.minScrollExtent);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(target, 130, scrollable: list);
  }
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
}
