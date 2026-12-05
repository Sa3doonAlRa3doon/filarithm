import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pasteboard/pasteboard.dart';

import '../../core/database/app_database.dart' as db;
import '../../core/ocr/ocr_post_processor.dart';
import '../../core/ocr/offline_ocr_service.dart';
import '../../core/domain/pricing_models.dart';
import '../../core/pricing/scan_price_estimator.dart';
import 'windows_region_picker.dart';

class ScannerPage extends StatefulWidget {
  const ScannerPage({super.key, this.active = true, this.database});

  final bool active;
  final db.AppDatabase? database;

  @override
  State<ScannerPage> createState() => _ScannerPageState();
}

bool get _isDesktopOcrPlatform => Platform.isLinux || Platform.isWindows;

class _ScannerPageState extends State<ScannerPage> with WidgetsBindingObserver {
  final _service = const OfflineOcrService();
  final _cameraPreviewKey = GlobalKey();
  CameraController? _camera;
  OcrEstimate? _estimate;
  bool _busy = false;
  bool _scanning = false;
  bool _startingCamera = false;
  bool _foreground = true;
  bool _cameraControlBusy = false;
  int _cameraGeneration = 0;
  Offset? _focusPoint;
  Future<void>? _cameraRelease;
  bool _manual = false;
  String? _lastImagePath;
  String? _sourceName;
  String? _error;
  int _rotationDegrees = 0;
  double _cropPercent = 0;
  double _perspectiveInset = 0;
  double _contrast = 1.25;
  bool _accuracyBoost = true;
  FlashMode _flashMode = FlashMode.off;
  double _minZoom = 1;
  double _maxZoom = 1;
  double _zoom = 1;

  @override
  void initState() {
    super.initState();
    if (Platform.isAndroid) {
      WidgetsBinding.instance.addObserver(this);
      if (widget.active) unawaited(_initializeCamera());
    }
  }

  @override
  void didUpdateWidget(covariant ScannerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!Platform.isAndroid || oldWidget.active == widget.active) return;
    if (widget.active) {
      unawaited(_initializeCamera());
    } else {
      unawaited(_disposeCamera());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cameraGeneration++;
    unawaited(_releaseCamera(_camera));
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _foreground = true;
      if (widget.active) unawaited(_initializeCamera());
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _foreground = false;
      unawaited(_disposeCamera());
    }
  }

  Future<void> _disposeCamera() async {
    _cameraGeneration++;
    final previous = _camera;
    setState(() {
      _camera = null;
      _focusPoint = null;
    });
    if (previous != null) {
      _cameraRelease = _releaseCamera(previous);
      await _cameraRelease;
    }
  }

  Future<void> _releaseCamera(CameraController? controller) async {
    try {
      await controller?.dispose();
    } on CameraException {
      // A camera session may already have been closed by Android.
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cameraReady =
        Platform.isAndroid &&
        widget.active &&
        _camera?.value.isInitialized == true;
    final content = ListView(
      padding: const EdgeInsets.fromLTRB(18, 22, 18, 36),
      children: [
        Text(
          'Scan to price',
          style: theme.textTheme.headlineMedium?.copyWith(
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'Read print time and filament from your slicer preview.',
          style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
        ),
        const SizedBox(height: 18),
        if (cameraReady) ...[
          _buildCameraPreview(context),
          const SizedBox(height: 12),
        ],
        _sourcePanel(context, cameraReady),
        const SizedBox(height: 8),
        if (cameraReady) ...[
          Row(
            children: [
              OutlinedButton.icon(
                onPressed: _busy ? null : _cycleFlash,
                icon: Icon(_flashIcon),
                label: Text(_flashLabel),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'Tap the preview to focus and set exposure',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ],
          ),
          if (_maxZoom > _minZoom)
            Row(
              children: [
                const Icon(Icons.zoom_out, size: 18),
                Expanded(
                  child: Slider(
                    value: _zoom,
                    min: _minZoom,
                    max: _maxZoom,
                    onChanged: _busy ? null : _setZoom,
                  ),
                ),
                const Icon(Icons.zoom_in, size: 18),
                SizedBox(
                  width: 42,
                  child: Text('${_zoom.toStringAsFixed(1)}x'),
                ),
              ],
            ),
          const SizedBox(height: 8),
        ],
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: const Text('Image correction'),
          children: [
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              value: _accuracyBoost,
              title: const Text('Accuracy boost'),
              subtitle: const Text(
                'Compares standard, enlarged, sharpened and low-contrast readings',
              ),
              onChanged: _busy
                  ? null
                  : (value) => setState(() => _accuracyBoost = value),
            ),
            DropdownButtonFormField<int>(
              initialValue: _rotationDegrees,
              decoration: const InputDecoration(labelText: 'Rotation'),
              items: const [
                DropdownMenuItem(value: 0, child: Text('Automatic / 0°')),
                DropdownMenuItem(value: 90, child: Text('90°')),
                DropdownMenuItem(value: 180, child: Text('180°')),
                DropdownMenuItem(value: 270, child: Text('270°')),
              ],
              onChanged: (value) =>
                  setState(() => _rotationDegrees = value ?? _rotationDegrees),
            ),
            _correctionSlider(
              'Crop each edge',
              _cropPercent,
              0,
              0.25,
              (value) => setState(() => _cropPercent = value),
              '${(_cropPercent * 100).round()}%',
            ),
            _correctionSlider(
              'Perspective top inset',
              _perspectiveInset,
              -0.25,
              0.25,
              (value) => setState(() => _perspectiveInset = value),
              '${(_perspectiveInset * 100).round()}%',
            ),
            _correctionSlider(
              'Contrast',
              _contrast,
              0.8,
              2,
              (value) => setState(() => _contrast = value),
              _contrast.toStringAsFixed(2),
            ),
            if (_lastImagePath != null)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton.icon(
                  onPressed: _busy
                      ? null
                      : () => _process(
                          _lastImagePath!,
                          sourceName: _sourceName ?? 'Image',
                          remember: true,
                        ),
                  icon: const Icon(Icons.refresh),
                  label: const Text('Rescan this image'),
                ),
              ),
          ],
        ),
        if (_busy) ...[
          const SizedBox(height: 12),
          const LinearProgressIndicator(),
          const SizedBox(height: 8),
          Text(_scanning ? 'Reading image offline…' : 'Getting image…'),
        ],
        if (_error != null) ...[
          const SizedBox(height: 16),
          Semantics(
            liveRegion: true,
            child: Text(
              _error!,
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ),
        ],
        if (_estimate != null) ...[
          const SizedBox(height: 14),
          Visibility(
            visible: !_busy,
            maintainState: true,
            child: _ResultCard(
              key: ValueKey(_estimate),
              estimate: _estimate!,
              manual: _manual,
              sourceName: _sourceName,
              database: widget.database,
            ),
          ),
        ],
      ],
    );
    final centered = Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1040),
        child: content,
      ),
    );
    if (!_isDesktopOcrPlatform) return centered;
    return DropTarget(
      onDragDone: (detail) async {
        if (!_busy && detail.files.isNotEmpty) {
          await _scanFile(detail.files.first);
        }
      },
      child: centered,
    );
  }

  Widget _sourcePanel(BuildContext context, bool cameraReady) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Color.lerp(scheme.surface, scheme.secondary, .06),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.document_scanner_outlined, color: scheme.secondary),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Print measurements',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                const Tooltip(
                  message: 'Images are processed on this device',
                  child: Icon(Icons.lock_outline, size: 18),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              _isDesktopOcrPlatform
                  ? 'Drop an image, browse files, or capture part of your screen.'
                  : 'Frame the slicer totals or choose a saved screenshot.',
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (cameraReady)
                  FilledButton.icon(
                    onPressed: _busy || _cameraControlBusy ? null : _capture,
                    icon: const Icon(Icons.camera_alt_outlined),
                    label: const Text('Capture result'),
                  ),
                if (!cameraReady && Platform.isAndroid && widget.active)
                  OutlinedButton.icon(
                    onPressed: _busy || _startingCamera
                        ? null
                        : _initializeCamera,
                    icon: const Icon(Icons.refresh),
                    label: const Text('Retry camera'),
                  ),
                if (cameraReady)
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _chooseImage,
                    icon: const Icon(Icons.image_outlined),
                    label: const Text('Choose image'),
                  )
                else
                  FilledButton.icon(
                    onPressed: _busy ? null : _chooseImage,
                    icon: const Icon(Icons.image_outlined),
                    label: const Text('Choose image'),
                  ),
                if (_isDesktopOcrPlatform) ...[
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _pasteImage,
                    icon: const Icon(Icons.content_paste),
                    label: const Text('Paste image'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _captureScreenRegion,
                    icon: const Icon(Icons.crop),
                    label: const Text('Select screen region'),
                  ),
                ],
                TextButton.icon(
                  onPressed: _busy ? null : _startManual,
                  icon: const Icon(Icons.edit_outlined),
                  label: const Text('Enter manually'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _startManual() {
    setState(() {
      _lastImagePath = null;
      _sourceName = null;
      _error = null;
      _manual = true;
      _estimate = OcrEstimate(
        rawText: '',
        durationSeconds: null,
        weightsMg: [],
        confidenceBasisPoints: 0,
      );
    });
  }

  Widget _buildCameraPreview(BuildContext context) {
    final screenHeight = MediaQuery.sizeOf(context).height;
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: (screenHeight * 0.53).clamp(160.0, 460.0),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(18),
          child: GestureDetector(
            key: _cameraPreviewKey,
            behavior: HitTestBehavior.opaque,
            onTapDown: _busy ? null : _focusCamera,
            child: CameraPreview(
              _camera!,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final point = _focusPoint;
                  return Stack(
                    children: [
                      if (point != null)
                        Positioned(
                          left: point.dx * constraints.maxWidth - 18,
                          top: point.dy * constraints.maxHeight - 18,
                          child: const Icon(
                            Icons.center_focus_strong,
                            size: 36,
                            color: Colors.white,
                          ),
                        ),
                      const Positioned(
                        left: 10,
                        right: 10,
                        bottom: 10,
                        child: Text(
                          'Fill the frame with the slicer totals',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: Colors.white,
                            backgroundColor: Colors.black54,
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _initializeCamera() async {
    if (!mounted ||
        !widget.active ||
        !_foreground ||
        _startingCamera ||
        _camera != null) {
      return;
    }
    final generation = _cameraGeneration;
    setState(() {
      _startingCamera = true;
      _error = null;
    });
    CameraController? controller;
    try {
      await _cameraRelease;
      final devices = await availableCameras();
      if (devices.isEmpty) {
        throw StateError('No camera was reported by Android.');
      }
      final selected = devices.firstWhere(
        (device) => device.lensDirection == CameraLensDirection.back,
        orElse: () => devices.first,
      );
      // Prefer a high-resolution still so small slicer labels survive the
      // camera capture. Some Huawei devices reject high stream sizes, so keep
      // a deterministic medium-resolution fallback instead of failing camera
      // startup entirely.
      controller = CameraController(
        selected,
        ResolutionPreset.high,
        enableAudio: false,
      );
      try {
        await controller.initialize();
      } on CameraException {
        await _releaseCamera(controller);
        controller = CameraController(
          selected,
          ResolutionPreset.medium,
          enableAudio: false,
        );
        await controller.initialize();
      }
      await _tryCameraControl(() => controller!.setFocusMode(FocusMode.auto));
      await _tryCameraControl(() => controller!.setFlashMode(FlashMode.off));
      var minZoom = 1.0;
      var maxZoom = 1.0;
      await _tryCameraControl(() async {
        final camera = controller!;
        final lower = await camera.getMinZoomLevel();
        final upper = await camera.getMaxZoomLevel();
        await camera.setZoomLevel(1.0.clamp(lower, upper).toDouble());
        minZoom = lower;
        maxZoom = upper;
      });
      if (!mounted ||
          !widget.active ||
          !_foreground ||
          generation != _cameraGeneration) {
        return;
      }
      setState(() {
        _camera = controller;
        _flashMode = FlashMode.off;
        _minZoom = minZoom;
        _maxZoom = maxZoom;
        _zoom = 1.0.clamp(minZoom, maxZoom).toDouble();
        _error = null;
      });
      controller = null;
    } catch (error) {
      if (mounted && generation == _cameraGeneration) {
        setState(() => _error = 'Camera unavailable: $error');
      }
    } finally {
      await _releaseCamera(controller);
      if (mounted) {
        setState(() => _startingCamera = false);
        if (generation != _cameraGeneration) unawaited(_initializeCamera());
      }
    }
  }

  Future<void> _tryCameraControl(Future<void> Function() change) async {
    try {
      await change();
    } on CameraException {
      // Vendor camera implementations can omit individual controls.
    }
  }

  IconData get _flashIcon {
    switch (_flashMode) {
      case FlashMode.torch:
        return Icons.flash_on;
      case FlashMode.auto:
        return Icons.flash_auto;
      case FlashMode.always:
        return Icons.flash_on;
      case FlashMode.off:
        return Icons.flash_off;
    }
  }

  String get _flashLabel {
    switch (_flashMode) {
      case FlashMode.torch:
        return 'Torch';
      case FlashMode.auto:
        return 'Flash auto';
      case FlashMode.always:
        return 'Flash on';
      case FlashMode.off:
        return 'Flash off';
    }
  }

  Future<void> _cycleFlash() async {
    final camera = _camera;
    if (camera == null) return;
    final next = switch (_flashMode) {
      FlashMode.off => FlashMode.auto,
      FlashMode.auto => FlashMode.torch,
      FlashMode.torch => FlashMode.off,
      FlashMode.always => FlashMode.off,
    };
    try {
      await camera.setFlashMode(next);
      if (mounted) setState(() => _flashMode = next);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Flash control is unavailable: $error')),
        );
      }
    }
  }

  Future<void> _setZoom(double value) async {
    final camera = _camera;
    if (camera == null) return;
    try {
      await camera.setZoomLevel(value);
      if (mounted) setState(() => _zoom = value);
    } catch (_) {
      // A camera can expose zoom levels but reject a value while switching
      // lenses. Keep the last accepted zoom and leave capture available.
    }
  }

  Future<void> _focusCamera(TapDownDetails details) async {
    final camera = _camera;
    if (_busy ||
        _cameraControlBusy ||
        camera == null ||
        !camera.value.isInitialized) {
      return;
    }
    final renderBox =
        _cameraPreviewKey.currentContext?.findRenderObject() as RenderBox?;
    if (renderBox == null) return;
    final local = renderBox.globalToLocal(details.globalPosition);
    final previewWidth = renderBox.size.width;
    final previewHeight = renderBox.size.height;
    if (previewWidth <= 0 || previewHeight <= 0) return;
    final point = Offset(
      (local.dx / previewWidth).clamp(0.0, 1.0),
      (local.dy / previewHeight).clamp(0.0, 1.0),
    );
    setState(() {
      _cameraControlBusy = true;
      _focusPoint = point;
    });
    try {
      await _tryCameraControl(() => camera.setFocusPoint(point));
      await _tryCameraControl(() => camera.setExposurePoint(point));
      await Future<void>.delayed(const Duration(milliseconds: 250));
    } finally {
      if (mounted) setState(() => _cameraControlBusy = false);
    }
  }

  Future<void> _capture() async {
    final camera = _camera;
    if (camera == null) return;
    if (_busy ||
        _cameraControlBusy ||
        !camera.value.isInitialized ||
        camera.value.isTakingPicture) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    XFile? image;
    try {
      image = await camera.takePicture();
      await _process(image.path, sourceName: 'Camera capture');
    } catch (error) {
      if (mounted) setState(() => _error = 'Camera capture failed: $error');
    } finally {
      if (image != null) {
        final temporary = File(image.path);
        if (await temporary.exists()) await temporary.delete();
      }
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _chooseImage() async {
    const images = XTypeGroup(
      label: 'Images',
      extensions: ['png', 'jpg', 'jpeg', 'webp', 'bmp'],
    );
    final file = await openFile(acceptedTypeGroups: [images]);
    if (file != null) await _scanFile(file);
  }

  Future<void> _scanFile(XFile file) =>
      _process(file.path, sourceName: file.name, remember: true);

  Future<void> _pasteImage() async {
    final temporary = File(
      '${Directory.systemTemp.path}${Platform.pathSeparator}filarithm_clipboard_${DateTime.now().microsecondsSinceEpoch}.png',
    );
    try {
      if (Platform.isWindows) {
        if (!await _saveWindowsClipboardImage(temporary.path)) {
          if (mounted) {
            setState(() => _error = 'The clipboard does not contain an image.');
          }
          return;
        }
      } else {
        final bytes = await Pasteboard.image;
        if (bytes == null || bytes.isEmpty) {
          if (mounted) {
            setState(() => _error = 'The clipboard does not contain an image.');
          }
          return;
        }
        await temporary.writeAsBytes(bytes, flush: true);
      }
      await _process(temporary.path, sourceName: 'Clipboard image');
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
  }

  Future<void> _captureScreenRegion() async {
    final temporary = File(
      '${Directory.systemTemp.path}${Platform.pathSeparator}filarithm_region_${DateTime.now().microsecondsSinceEpoch}.png',
    );
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (Platform.isWindows) {
        final crop = await chooseWindowsRegion(context);
        if (crop == null) return;
        await temporary.writeAsBytes(crop, flush: true);
      } else {
        await _captureLinuxRegion(temporary.path);
      }
      await _process(temporary.path, sourceName: 'Screen region');
    } catch (error) {
      if (mounted) setState(() => _error = 'Screen capture failed: $error');
    } finally {
      if (await temporary.exists()) await temporary.delete();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _saveWindowsClipboardImage(String outputPath) async {
    final escapedPath = outputPath.replaceAll("'", "''");
    final script =
        '''
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
\$output = '$escapedPath'
\$image = [System.Windows.Forms.Clipboard]::GetImage()
if (\$null -ne \$image) {
  try {
    \$image.Save(\$output, [System.Drawing.Imaging.ImageFormat]::Png)
    exit 0
  } finally {
    \$image.Dispose()
  }
}
exit 4
''';
    return _runWindowsCaptureCommand(script, outputPath);
  }

  Future<bool> _runWindowsCaptureCommand(
    String script,
    String outputPath,
  ) async {
    // Windows PowerShell's EncodedCommand takes UTF-16LE, including for paths
    // with non-ASCII file names.
    final encoded = base64Encode([
      for (final unit in script.codeUnits) ...[unit & 0xFF, unit >> 8],
    ]);
    try {
      final result = await Process.run('powershell.exe', [
        '-NoProfile',
        '-NonInteractive',
        '-STA',
        '-EncodedCommand',
        encoded,
      ]);
      return result.exitCode == 0 && await File(outputPath).exists();
    } on ProcessException {
      return false;
    }
  }

  Future<void> _captureLinuxRegion(String outputPath) async {
    const candidates = [
      ('gnome-screenshot', ['-a', '-f']),
      ('spectacle', ['-r', '-o']),
      ('import', <String>[]),
    ];
    for (final candidate in candidates) {
      try {
        final arguments = [...candidate.$2, outputPath];
        final result = await Process.run(candidate.$1, arguments);
        if (result.exitCode == 0 && await File(outputPath).exists()) return;
      } on ProcessException {
        // Try the next desktop capture utility.
      }
    }
    throw StateError(
      'Ubuntu screen selection needs gnome-screenshot, spectacle, or ImageMagick (import).',
    );
  }

  Future<void> _process(
    String path, {
    required String sourceName,
    bool remember = false,
  }) async {
    if (!mounted || _scanning) return;
    _scanning = true;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final options = OcrPreprocessOptions(
        rotationDegrees: _rotationDegrees.toDouble(),
        cropLeft: _cropPercent,
        cropTop: _cropPercent,
        cropRight: _cropPercent,
        cropBottom: _cropPercent,
        perspectiveTopInset: _perspectiveInset,
        contrast: _contrast,
      );
      final estimate = await _service.scan(
        path,
        options: options,
        accuracyBoost: _accuracyBoost,
      );
      if (!mounted) return;
      setState(() {
        _estimate = estimate;
        _sourceName = sourceName;
        _manual = false;
        _lastImagePath = remember ? path : null;
      });
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      _scanning = false;
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _correctionSlider(
    String label,
    double value,
    double minimum,
    double maximum,
    ValueChanged<double> onChanged,
    String valueLabel,
  ) {
    return Row(
      children: [
        SizedBox(width: 150, child: Text(label)),
        Expanded(
          child: Slider(
            value: value,
            min: minimum,
            max: maximum,
            onChanged: onChanged,
          ),
        ),
        SizedBox(width: 52, child: Text(valueLabel)),
      ],
    );
  }
}

class _ResultCard extends StatefulWidget {
  const _ResultCard({
    required this.estimate,
    required this.manual,
    this.sourceName,
    this.database,
    super.key,
  });

  final OcrEstimate estimate;
  final bool manual;
  final String? sourceName;
  final db.AppDatabase? database;

  @override
  State<_ResultCard> createState() => _ResultCardState();
}

class _ResultCardState extends State<_ResultCard> {
  late final TextEditingController _duration;
  late final List<_ScanMaterialRow> _materials;
  late final TextEditingController _electricityRate;
  late final TextEditingController _laborRate;
  late final TextEditingController _machineRate;
  late final TextEditingController _printerWatts;
  late final TextEditingController _failurePercent;
  late final TextEditingController _marginPercent;
  late final TextEditingController _batchQuantity;
  final _plateRuns = TextEditingController(text: '1');
  late final TextEditingController _vatPercent;
  late final TextEditingController _minimumOrder;
  late final TextEditingController _setupMinutes;
  late final TextEditingController _finishingMinutes;
  late final TextEditingController _unitPackaging;
  late final TextEditingController _orderPackaging;
  late final TextEditingController _shipping;
  String? _validation;
  PriceBreakdown? _scanPrice;
  bool _reviewed = false;
  final _priceKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    final seconds = widget.estimate.durationSeconds;
    _duration = TextEditingController(
      text: seconds == null
          ? ''
          : '${(seconds ~/ 3600).toString().padLeft(2, '0')}:${((seconds % 3600) ~/ 60).toString().padLeft(2, '0')}:${(seconds % 60).toString().padLeft(2, '0')}',
    );
    _materials = [
      for (var index = 0; index < widget.estimate.weightsMg.length; index++)
        _ScanMaterialRow(
          grams: _decimal(widget.estimate.weightsMg[index] / 1000, 3),
          color: index < widget.estimate.materials.length
              ? widget.estimate.materials[index].colorHex ??
                    widget.estimate.materials[index].colorName ??
                    ''
              : '',
        ),
      if (widget.estimate.weightsMg.isEmpty) _ScanMaterialRow(),
    ];
    _electricityRate = TextEditingController(text: '0.30');
    _laborRate = TextEditingController(text: '30');
    _machineRate = TextEditingController(text: '5');
    _printerWatts = TextEditingController(text: '200');
    _failurePercent = TextEditingController(text: '5');
    _marginPercent = TextEditingController(text: '40');
    _batchQuantity = TextEditingController(text: '1');
    _vatPercent = TextEditingController(text: '0');
    _minimumOrder = TextEditingController(text: '0');
    _setupMinutes = TextEditingController(text: '0');
    _finishingMinutes = TextEditingController(text: '0');
    _unitPackaging = TextEditingController(text: '0');
    _orderPackaging = TextEditingController(text: '0');
    _shipping = TextEditingController(text: '0');
  }

  @override
  void dispose() {
    _duration.dispose();
    for (final material in _materials) {
      material.dispose();
    }
    for (final controller in [
      _electricityRate,
      _laborRate,
      _machineRate,
      _printerWatts,
      _failurePercent,
      _marginPercent,
      _batchQuantity,
      _plateRuns,
      _vatPercent,
      _minimumOrder,
      _setupMinutes,
      _finishingMinutes,
      _unitPackaging,
      _orderPackaging,
      _shipping,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final price = _scanPrice;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 12,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  widget.manual ? 'Manual estimate' : 'Confirm detected values',
                  style: theme.textTheme.titleLarge,
                ),
                Chip(
                  avatar: Icon(
                    _reviewed
                        ? Icons.verified_outlined
                        : Icons.fact_check_outlined,
                    size: 17,
                  ),
                  label: Text(_reviewed ? 'Reviewed' : 'Review details'),
                ),
              ],
            ),
            if (widget.sourceName case final source?)
              Text(source, style: TextStyle(color: scheme.onSurfaceVariant)),
            if (widget.estimate.measurementsDisagree)
              _reviewNote(
                'Some readings disagree. Check the time and grams in the slicer.',
                Icons.warning_amber,
              ),
            if (!widget.manual && widget.estimate.weightsMg.isEmpty)
              _reviewNote(
                'Weight was unreadable. Enter the filament grams below or rescan.',
                Icons.info_outline,
              ),
            if (!widget.manual && widget.estimate.durationSeconds == null)
              _reviewNote(
                'Time was unreadable. Enter the slicer time below or rescan.',
                Icons.info_outline,
              ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                SizedBox(
                  width: 212,
                  child: TextField(
                    controller: _duration,
                    decoration: const InputDecoration(
                      labelText: 'Print time per plate',
                      hintText: 'HH:MM:SS or 2h15m',
                    ),
                    onChanged: (_) => _invalidatePrice(),
                  ),
                ),
                _pricingField(
                  _batchQuantity,
                  'Units per plate',
                  'units',
                  integer: true,
                ),
                _pricingField(
                  _plateRuns,
                  'Print runs',
                  'plates',
                  integer: true,
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Each run repeats the time and grams shown for one plate.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            for (var index = 0; index < _materials.length; index++)
              _buildMaterial(context, index, _materials[index]),
            OutlinedButton.icon(
              onPressed: _addMaterialRow,
              icon: const Icon(Icons.add_circle_outline),
              label: const Text('Add filament color'),
            ),
            if (_hasCrealityTotal)
              _reviewNote(
                'Creality line types are already included. If you add colors, split the scanned total across the rows.',
                Icons.info_outline,
              ),
            if (widget.estimate.sampledHexColors.isNotEmpty)
              _buildDetectedSwatches(context),
            const SizedBox(height: 8),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('Production rates and extras'),
              subtitle: const Text(
                'Check the starting rates before using the estimate',
              ),
              children: [
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    _pricingField(_electricityRate, 'Electricity', 'AED / kWh'),
                    _pricingField(_laborRate, 'Labour rate', 'AED / hour'),
                    _pricingField(_machineRate, 'Machine rate', 'AED / hour'),
                    _pricingField(_printerWatts, 'Printer power', 'W'),
                    _pricingField(_failurePercent, 'Failure allowance', '%'),
                    _pricingField(_marginPercent, 'Target margin', '%'),
                    _pricingField(_vatPercent, 'VAT', '%'),
                    _pricingField(_minimumOrder, 'Minimum order', 'AED'),
                    _pricingField(_setupMinutes, 'Setup labour', 'minutes'),
                    _pricingField(
                      _finishingMinutes,
                      'Finishing / unit',
                      'minutes',
                    ),
                    _pricingField(_unitPackaging, 'Packaging / unit', 'AED'),
                    _pricingField(_orderPackaging, 'Order packaging', 'AED'),
                    _pricingField(_shipping, 'Shipping', 'AED'),
                  ],
                ),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton.icon(
                    onPressed: _resetPricingDefaults,
                    icon: const Icon(Icons.restart_alt),
                    label: const Text('Reset production rates'),
                  ),
                ),
              ],
            ),
            if (widget.estimate.rawText.trim().isNotEmpty)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: const Text('Recognized text'),
                children: [SelectableText(widget.estimate.rawText)],
              ),
            if (_validation != null)
              Semantics(
                liveRegion: true,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(
                    _validation!,
                    style: TextStyle(color: scheme.error),
                  ),
                ),
              ),
            FilledButton.icon(
              onPressed: price == null ? () => _recalculatePrice() : null,
              icon: const Icon(Icons.calculate_outlined),
              label: Text(
                widget.manual
                    ? 'Calculate price'
                    : 'Confirm and calculate price',
              ),
            ),
            if (price != null) ...[
              const SizedBox(height: 12),
              _ScanPriceCard(key: _priceKey, breakdown: price),
            ],
          ],
        ),
      ),
    );
  }

  Widget _reviewNote(String message, IconData icon) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: Theme.of(context).colorScheme.secondary),
          const SizedBox(width: 8),
          Expanded(child: Text(message)),
        ],
      ),
    );
  }

  Widget _buildDetectedSwatches(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 6, bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Color.lerp(scheme.surface, scheme.secondary, .04),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.palette_outlined, size: 18, color: scheme.secondary),
              const SizedBox(width: 8),
              const Expanded(child: Text('Detected color swatches')),
              Text(
                'Tap to assign',
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final hex in widget.estimate.sampledHexColors)
                ActionChip(
                  key: ValueKey('detected-swatch-$hex'),
                  avatar: CircleAvatar(
                    radius: 9,
                    backgroundColor: _swatchColor(hex),
                  ),
                  label: Text(hex),
                  onPressed: () => _assignDetectedSwatch(hex),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Color _swatchColor(String hex) {
    final value = int.tryParse(hex.replaceFirst('#', ''), radix: 16);
    return value == null
        ? Theme.of(context).colorScheme.outline
        : Color(0xFF000000 | value);
  }

  void _assignDetectedSwatch(String hex) {
    final index = _materials.indexWhere((row) => row.color.text.trim().isEmpty);
    if (index < 0) {
      _materials.add(_ScanMaterialRow(color: hex));
    } else {
      _materials[index].color.text = hex;
    }
    _invalidatePrice();
  }

  Widget _buildMaterial(BuildContext context, int index, _ScanMaterialRow row) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: ObjectKey(row),
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Color.lerp(scheme.surface, scheme.secondary, .035),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Filament ${index + 1}',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
              if (_materials.length > 1)
                IconButton(
                  onPressed: () => _removeMaterial(row),
                  tooltip: 'Remove filament ${index + 1}',
                  icon: const Icon(Icons.close, size: 18),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 12,
            runSpacing: 8,
            children: [
              SizedBox(
                width: 160,
                child: TextField(
                  controller: row.grams,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: InputDecoration(
                    labelText: _hasCrealityTotal && _materials.length == 1
                        ? 'Total filament'
                        : 'Filament weight',
                    suffixText: 'g',
                  ),
                  onChanged: (_) => _invalidatePrice(),
                ),
              ),
              SizedBox(
                width: 180,
                child: TextField(
                  controller: row.color,
                  decoration: const InputDecoration(
                    labelText: 'Color (optional)',
                  ),
                  onChanged: (_) => _invalidatePrice(),
                ),
              ),
              _pricingField(row.rate, 'Filament price', 'AED / kg'),
            ],
          ),
          if (widget.database != null)
            TextButton.icon(
              onPressed: () => _pickMaterial(row),
              icon: const Icon(Icons.inventory_2_outlined, size: 18),
              label: const Text('Use saved material'),
            ),
        ],
      ),
    );
  }

  Future<void> _pickMaterial(_ScanMaterialRow row) async {
    final database = widget.database;
    if (database == null) return;
    final profiles = await showDialog<db.MaterialProfile>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Choose a saved material'),
        children: [
          FutureBuilder(
            future: database.select(database.materialProfiles).get(),
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text(
                    'Saved materials could not be loaded. Enter your price manually.',
                  ),
                );
              }
              if (!snapshot.hasData) {
                return const Center(child: CircularProgressIndicator());
              }
              final materials =
                  snapshot.data!
                      .where(
                        (item) =>
                            item.nominalMassMg > 0 &&
                            item.spoolPriceMicros >= 0,
                      )
                      .toList()
                    ..sort(
                      (a, b) =>
                          a.name.toLowerCase().compareTo(b.name.toLowerCase()),
                    );
              if (materials.isEmpty) {
                return const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text(
                    'Add a priced material in Inventory to use it here.',
                  ),
                );
              }
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final item in materials)
                    SimpleDialogOption(
                      onPressed: () => Navigator.pop(context, item),
                      child: Text(
                        '${item.name} · ${_decimal(item.spoolPriceMicros / item.nominalMassMg, 2)} AED/kg',
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
    if (!mounted || profiles == null || !_materials.contains(row)) return;
    row.color.text = profiles.name;
    row.rate.text = _decimal(
      profiles.spoolPriceMicros / profiles.nominalMassMg,
      6,
    );
    _invalidatePrice();
  }

  void _addMaterialRow() {
    setState(() => _materials.add(_ScanMaterialRow()));
    _invalidatePrice();
  }

  void _removeMaterial(_ScanMaterialRow row) {
    if (_materials.length < 2) return;
    setState(() => _materials.remove(row));
    _invalidatePrice();
    WidgetsBinding.instance.addPostFrameCallback((_) => row.dispose());
  }

  void _invalidatePrice() {
    setState(() {
      _reviewed = false;
      _scanPrice = null;
      _validation = null;
    });
  }

  Widget _pricingField(
    TextEditingController controller,
    String label,
    String suffix, {
    bool integer = false,
  }) {
    return SizedBox(
      width: 180,
      child: TextField(
        controller: controller,
        keyboardType: TextInputType.numberWithOptions(decimal: !integer),
        decoration: InputDecoration(labelText: label, suffixText: suffix),
        onChanged: (_) {
          if (_reviewed) _recalculatePrice();
        },
      ),
    );
  }

  void _recalculatePrice() {
    final jumpToPrice = !_reviewed;
    try {
      final seconds = _parseDuration(_duration.text.trim());
      if (seconds == null) {
        throw const FormatException(
          'Enter a valid print time, such as 02:15:00 or 2h15m.',
        );
      }
      final weights = [
        for (var index = 0; index < _materials.length; index++)
          _grams(_materials[index], index),
      ];
      final sum = weights.fold<double>(0, (total, value) => total + value);
      if (sum <= 0) {
        throw const FormatException('Enter a filament weight above zero.');
      }
      if (_hasCrealityTotal && weights.length > 1) {
        final scanned = widget.estimate.weightsMg.single / 1000;
        if ((weights.first - scanned).abs() < 0.0005 &&
            sum > scanned + 0.0005) {
          throw const FormatException(
            'The first row still contains the entire Creality total. Split that weight across your colors.',
          );
        }
      }
      final price = const ScanPriceEstimator().calculate(
        estimate: widget.estimate,
        durationSeconds: seconds,
        weightsGrams: weights,
        colors: [for (final row in _materials) row.color.text.trim()],
        pricing: ScanPricingInputs(
          spoolPriceMicrosPerKg: ScanPricingDefaults.spoolPriceMicrosPerKg,
          spoolPricesMicrosPerKgByTool: [
            for (var index = 0; index < _materials.length; index++)
              _micros(_materials[index].rate, 'Filament ${index + 1} price'),
          ],
          electricityRateMicrosPerKwh: _micros(
            _electricityRate,
            'Electricity rate',
          ),
          laborRateMicrosPerHour: _micros(_laborRate, 'Labour rate'),
          machineRateMicrosPerHour: _micros(_machineRate, 'Machine rate'),
          printerWatts: _integer(_printerWatts, 'Printer power'),
          failureAllowanceBasisPoints: _basisPoints(
            _failurePercent,
            'Failure allowance',
          ),
          targetMarginBasisPoints: _basisPoints(
            _marginPercent,
            'Target margin',
          ),
          batchQuantity: _integer(_batchQuantity, 'Units per plate'),
          plateRuns: _integer(_plateRuns, 'Print runs'),
          taxBasisPoints: _basisPoints(_vatPercent, 'VAT'),
          minimumOrderMicros: _micros(_minimumOrder, 'Minimum order'),
          setupLaborMinutes: _integer(_setupMinutes, 'Setup labour'),
          perUnitFinishingMinutes: _integer(
            _finishingMinutes,
            'Finishing minutes',
          ),
          perUnitPackagingMicros: _micros(_unitPackaging, 'Packaging per unit'),
          orderPackagingMicros: _micros(_orderPackaging, 'Order packaging'),
          shippingMicros: _micros(_shipping, 'Shipping'),
        ),
      );
      if (!mounted) return;
      setState(() {
        _validation = null;
        _scanPrice = price;
        _reviewed = true;
      });
      if (jumpToPrice) {
        FocusManager.instance.primaryFocus?.unfocus();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          final target = _priceKey.currentContext;
          if (target != null) {
            unawaited(
              Scrollable.ensureVisible(
                target,
                alignment: 0.9,
                duration: const Duration(milliseconds: 220),
              ),
            );
          }
        });
      }
    } on FormatException catch (error) {
      setState(() {
        _scanPrice = null;
        _validation = error.message;
      });
    } on ArgumentError catch (error) {
      setState(() {
        _scanPrice = null;
        _validation = error.message?.toString() ?? 'Check the pricing values.';
      });
    }
  }

  void _resetPricingDefaults() {
    _electricityRate.text = '0.30';
    _laborRate.text = '30';
    _machineRate.text = '5';
    _printerWatts.text = '200';
    _failurePercent.text = '5';
    _marginPercent.text = '40';
    _vatPercent.text = '0';
    _minimumOrder.text = '0';
    _setupMinutes.text = '0';
    _finishingMinutes.text = '0';
    _unitPackaging.text = '0';
    _orderPackaging.text = '0';
    _shipping.text = '0';
    if (_reviewed) _recalculatePrice();
  }

  double _grams(_ScanMaterialRow row, int index) {
    final grams = _number(row.grams);
    if (grams == null || !grams.isFinite || grams < 0 || grams > 100000) {
      throw FormatException(
        'Enter a valid weight in grams for filament ${index + 1}.',
      );
    }
    return grams;
  }

  double? _number(TextEditingController controller) =>
      double.tryParse(controller.text.trim().replaceAll(',', '.'));

  int _micros(TextEditingController controller, String label) {
    final value = _number(controller);
    if (value == null || !value.isFinite || value < 0 || value > 1000000) {
      throw FormatException('$label must be a non-negative number.');
    }
    return (value * 1000000).round();
  }

  int _integer(TextEditingController controller, String label) {
    final value = int.tryParse(controller.text.trim());
    if (value == null || value < 0 || value > 10000) {
      throw FormatException('$label must be a whole number from 0 to 10,000.');
    }
    return value;
  }

  int _basisPoints(TextEditingController controller, String label) {
    final value = _number(controller);
    if (value == null || !value.isFinite || value < 0 || value > 99.99) {
      throw FormatException('$label must be between 0 and 99.99%.');
    }
    return (value * 100).round();
  }

  int? _parseDuration(String value) {
    final match = RegExp(r'^(\d{1,3}):(\d{2}):(\d{2})$').firstMatch(value);
    final human = RegExp(
      r'^(?=\d)(?:(\d{1,3})\s*h\s*)?(?:(\d{1,3})\s*m\s*)?(?:(\d{1,3})\s*s)?$',
      caseSensitive: false,
    ).firstMatch(value);
    final duration = match ?? human;
    if (duration == null) return null;
    final hours = int.parse(duration.group(1) ?? '0');
    final minutes = int.parse(duration.group(2) ?? '0');
    final seconds = int.parse(duration.group(3) ?? '0');
    if (match != null && (minutes >= 60 || seconds >= 60)) return null;
    final total = hours * 3600 + minutes * 60 + seconds;
    return total > 0 ? total : null;
  }

  bool get _hasCrealityTotal => widget.estimate.materials.any(
    (material) => material.provenance == 'creality preview total',
  );
}

class _ScanMaterialRow {
  _ScanMaterialRow({String grams = '', String color = ''})
    : grams = TextEditingController(text: grams),
      color = TextEditingController(text: color);

  final TextEditingController grams;
  final TextEditingController color;
  final rate = TextEditingController(text: '80');

  void dispose() {
    grams.dispose();
    color.dispose();
    rate.dispose();
  }
}

String _decimal(double value, int fractionDigits) =>
    value.toStringAsFixed(fractionDigits).replaceFirst(RegExp(r'\.?0+$'), '');

class _ScanPriceCard extends StatelessWidget {
  const _ScanPriceCard({required this.breakdown, super.key});
  final PriceBreakdown breakdown;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    String money(int micros) => (micros / 1000000).toStringAsFixed(2);
    final total = '${money(breakdown.finalPriceMicros)} AED';
    final perUnit =
        'AED ${money((breakdown.finalPriceMicros / breakdown.finishedUnits).round())}';
    final duration =
        '${breakdown.totalDurationSeconds ~/ 3600}h ${((breakdown.totalDurationSeconds % 3600) ~/ 60).toString().padLeft(2, '0')}m';
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF163C3D), Color(0xFF152B37)],
        ),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: scheme.secondary.withValues(alpha: .48)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Estimated selling price', style: theme.textTheme.titleMedium),
            Semantics(
              liveRegion: true,
              child: Text(
                total,
                style: theme.textTheme.headlineMedium?.copyWith(
                  color: scheme.secondary,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            Text(
              '$perUnit per unit · ${breakdown.finishedUnits} ${breakdown.finishedUnits == 1 ? 'unit' : 'units'} · $duration print time',
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 12,
              runSpacing: 6,
              children: [
                Text('Cost AED ${money(breakdown.totalCostMicros)}'),
                Text('Profit AED ${money(breakdown.netProfitMicros)}'),
                Text('Material AED ${money(breakdown.materialMicros)}'),
                if (breakdown.taxMicros > 0)
                  Text('VAT AED ${money(breakdown.taxMicros)}'),
              ],
            ),
            if (breakdown.minimumFloorApplied)
              Text(
                'Minimum order added AED ${money(breakdown.minimumFloorAdjustmentMicros)}',
              ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () async {
                await Clipboard.setData(
                  ClipboardData(
                    text:
                        'Filarithm estimate\nTotal: $total\nUnits: ${breakdown.finishedUnits}\nPer unit: $perUnit\nPrint time: $duration',
                  ),
                );
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Estimate copied')),
                  );
                }
              },
              icon: const Icon(Icons.copy_outlined),
              label: const Text('Copy estimate'),
            ),
          ],
        ),
      ),
    );
  }
}
