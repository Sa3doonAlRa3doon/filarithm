import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';

const _channel = MethodChannel('filarithm/windows_ocr');

/// The display snapshot stays in memory. Returning null discards it.
Future<Uint8List?> chooseWindowsRegion(BuildContext context) async {
  final screen = await _channel.invokeMapMethod<String, Object?>(
    'captureMonitor',
  );
  final bytes = screen?['bmp'];
  final width = screen?['width'];
  final height = screen?['height'];
  if (bytes is! Uint8List ||
      width is! int ||
      height is! int ||
      width <= 0 ||
      height <= 0 ||
      bytes.isEmpty) {
    throw const FormatException('Windows did not return a display snapshot.');
  }
  if (!context.mounted) return null;
  final region = await showDialog<Rect>(
    context: context,
    builder: (context) => WindowsRegionPicker(
      bytes: bytes,
      pixelWidth: width,
      pixelHeight: height,
    ),
  );
  if (region == null) return null;
  return compute(_cropRegion, (
    bytes,
    region.left.toInt(),
    region.top.toInt(),
    region.width.toInt(),
    region.height.toInt(),
  ));
}

Uint8List _cropRegion((Uint8List, int, int, int, int) request) {
  final (bytes, x, y, width, height) = request;
  final source = image.decodeBmp(bytes);
  if (source == null) {
    throw const FormatException('The display snapshot could not be decoded.');
  }
  return image.encodePng(
    image.copyCrop(source, x: x, y: y, width: width, height: height),
    level: 1,
  );
}

class WindowsRegionPicker extends StatefulWidget {
  const WindowsRegionPicker({
    super.key,
    required this.bytes,
    required this.pixelWidth,
    required this.pixelHeight,
  });

  final Uint8List bytes;
  final int pixelWidth;
  final int pixelHeight;

  @override
  State<WindowsRegionPicker> createState() => _WindowsRegionPickerState();
}

class _WindowsRegionPickerState extends State<WindowsRegionPicker> {
  Offset? _anchor;
  Rect? _selection;

  Offset _normalized(Offset position, Size display) => Offset(
    (position.dx / display.width).clamp(0, 1),
    (position.dy / display.height).clamp(0, 1),
  );

  Rect? get _pixelSelection {
    final region = _selection;
    if (region == null) return null;
    final pixel = Rect.fromLTRB(
      (region.left * widget.pixelWidth).floorToDouble(),
      (region.top * widget.pixelHeight).floorToDouble(),
      (region.right * widget.pixelWidth).ceilToDouble(),
      (region.bottom * widget.pixelHeight).ceilToDouble(),
    );
    return pixel.width >= 24 && pixel.height >= 24 ? pixel : null;
  }

  @override
  Widget build(BuildContext context) {
    final area = MediaQuery.sizeOf(context);
    final selection = _pixelSelection;
    final region = _selection;
    final selectionColor = Theme.of(context).colorScheme.secondary;
    return AlertDialog(
      backgroundColor: Theme.of(context).colorScheme.surface,
      title: const Text('Select the slicer totals'),
      content: SizedBox(
        width: math.min(950, area.width * .8),
        height: math.min(580, area.height * .62),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final scale = math.min(
              constraints.maxWidth / widget.pixelWidth,
              constraints.maxHeight / widget.pixelHeight,
            );
            final display = Size(
              widget.pixelWidth * scale,
              widget.pixelHeight * scale,
            );
            return Center(
              child: SizedBox.fromSize(
                size: display,
                child: MouseRegion(
                  cursor: SystemMouseCursors.precise,
                  child: GestureDetector(
                    key: const ValueKey('screen-region-preview'),
                    behavior: HitTestBehavior.opaque,
                    onPanDown: (event) {
                      _anchor = _normalized(event.localPosition, display);
                      setState(() => _selection = null);
                    },
                    onPanUpdate: (event) => setState(() {
                      _selection = Rect.fromPoints(
                        _anchor!,
                        _normalized(event.localPosition, display),
                      );
                    }),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Image.memory(
                          widget.bytes,
                          fit: BoxFit.fill,
                          semanticLabel: 'Current monitor snapshot',
                        ),
                        if (region != null)
                          Positioned.fromRect(
                            rect: Rect.fromLTRB(
                              region.left * display.width,
                              region.top * display.height,
                              region.right * display.width,
                              region.bottom * display.height,
                            ),
                            child: IgnorePointer(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: selectionColor.withValues(alpha: .15),
                                  border: Border.all(
                                    color: selectionColor,
                                    width: 2,
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: selection == null
              ? null
              : () => Navigator.pop(context, selection),
          child: const Text('Scan selection'),
        ),
      ],
    );
  }
}
