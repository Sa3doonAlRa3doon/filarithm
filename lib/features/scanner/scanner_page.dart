import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pasteboard/pasteboard.dart';

import '../../core/ocr/ocr_post_processor.dart';
import '../../core/ocr/offline_ocr_service.dart';
import '../../core/domain/pricing_models.dart';
import '../../core/pricing/scan_price_estimator.dart';

class ScannerPage extends StatefulWidget {
  const ScannerPage({super.key, this.active = true});

  final bool active;

  @override
  State<ScannerPage> createState() => _ScannerPageState();
}

bool get _isDesktopOcrPlatform => Platform.isLinux || Platform.isWindows;

class _ScannerPageState extends State<ScannerPage> {
  final _service = const OfflineOcrService();
  final _postProcessor = const OcrPostProcessor();
  CameraController? _camera;
  OcrEstimate? _estimate;
  bool _busy = false;
  bool _confirmed = false;
  String? _error;
  int _rotationDegrees = 0;
  double _cropPercent = 0;
  double _perspectiveInset = 0;
  double _contrast = 1.25;

  @override
  void initState() {
    super.initState();
    if (Platform.isAndroid && widget.active) unawaited(_initializeCamera());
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
    _camera?.dispose();
    super.dispose();
  }

  Future<void> _disposeCamera() async {
    final previous = _camera;
    _camera = null;
    await previous?.dispose();
    if (mounted) {
      setState(() {
        _error = null;
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final content = ListView(
      padding: const EdgeInsets.all(24),
      children: [
        Text(
          'Offline slicer scanner',
          style: Theme.of(context).textTheme.headlineMedium
              ?.copyWith(fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 6),
        Text(
          '${_service.engineName} · images stay on this device',
          style: const TextStyle(color: Colors.white70),
        ),
        const SizedBox(height: 22),
        if (Platform.isAndroid &&
            widget.active &&
            _camera?.value.isInitialized == true)
          ClipRRect(
            borderRadius: BorderRadius.circular(18),
            child: AspectRatio(
              aspectRatio: _camera!.value.aspectRatio,
              child: CameraPreview(_camera!),
            ),
          )
        else
          Container(
            height: 220,
            decoration: BoxDecoration(
              color: const Color(0xFF151F33),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: Colors.white12),
            ),
            child: const Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.image_search, size: 52, color: Colors.white38),
                  SizedBox(height: 12),
                  Text('Choose a slicer screenshot or image'),
                ],
              ),
            ),
          ),
        const SizedBox(height: 16),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: const Text('Image correction'),
          subtitle: const Text(
            'Crop, rotate, perspective, scale, grayscale and contrast run offline',
          ),
          children: [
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
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            if (Platform.isAndroid &&
                widget.active &&
                _camera?.value.isInitialized == true)
              FilledButton.icon(
                onPressed: _busy ? null : _capture,
                icon: const Icon(Icons.camera_alt),
                label: const Text('Capture result'),
              ),
            if (Platform.isAndroid &&
                widget.active &&
                _camera?.value.isInitialized != true)
              OutlinedButton.icon(
                onPressed: _busy ? null : _initializeCamera,
                icon: const Icon(Icons.refresh),
                label: const Text('Retry camera'),
              ),
            OutlinedButton.icon(
              onPressed: _busy ? null : _chooseImage,
              icon: const Icon(Icons.add_photo_alternate_outlined),
              label: const Text('Choose image'),
            ),
            if (_isDesktopOcrPlatform)
              OutlinedButton.icon(
                onPressed: _busy ? null : _pasteImage,
                icon: const Icon(Icons.content_paste),
                label: const Text('Paste clipboard image'),
              ),
            if (_isDesktopOcrPlatform)
              OutlinedButton.icon(
                onPressed: _busy ? null : _captureScreenRegion,
                icon: const Icon(Icons.select_all),
                label: const Text('Select screen region'),
              ),
            if (_busy) const CircularProgressIndicator(),
          ],
        ),
        if (_error != null) ...[
          const SizedBox(height: 16),
          Text(_error!, style: const TextStyle(color: Colors.redAccent)),
        ],
        if (_estimate != null) ...[
          const SizedBox(height: 24),
          _ResultCard(
            key: ValueKey(_estimate),
            estimate: _estimate!,
            confirmed: _confirmed,
            onConfirmed: () {
              setState(() => _confirmed = true);
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('OCR values confirmed and ready for pricing.'),
                ),
              );
            },
          ),
        ],
      ],
    );
    if (!_isDesktopOcrPlatform) return content;
    return DropTarget(
      onDragDone: (detail) async {
        if (detail.files.isNotEmpty) await _process(detail.files.first.path);
      },
      child: content,
    );
  }

  Future<void> _initializeCamera() async {
    if (!widget.active) return;
    final previous = _camera;
    _camera = null;
    await previous?.dispose();
    if (mounted) {
      setState(() {
        _busy = true;
        _error = null;
      });
    }
    CameraController? controller;
    try {
      final devices = await availableCameras();
      if (devices.isEmpty) {
        throw StateError('No camera was reported by Android.');
      }
      final selected = devices.firstWhere(
        (device) => device.lensDirection == CameraLensDirection.back,
        orElse: () => devices.first,
      );
      controller = CameraController(
        selected,
        // Medium is sufficient for slicer text and avoids initialization
        // failures on devices that reject the highest stream size.
        ResolutionPreset.medium,
        enableAudio: false,
      );
      await controller.initialize();
      if (!mounted || !widget.active) {
        await controller.dispose();
        controller = null;
        return;
      }
      setState(() {
        _camera = controller;
        _error = null;
      });
      controller = null;
    } catch (error) {
      if (mounted) setState(() => _error = 'Camera unavailable: $error');
    } finally {
      await controller?.dispose();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _capture() async {
    final camera = _camera;
    if (camera == null) return;
    if (!camera.value.isInitialized || camera.value.isTakingPicture) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    XFile? image;
    try {
      image = await camera.takePicture();
      await _process(image.path);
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
    if (file != null) await _process(file.path);
  }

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
      await _process(temporary.path);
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
        if (!await _captureWindowsRegion(temporary.path)) {
          if (mounted) {
            setState(
              () =>
                  _error = 'Screen selection was canceled or copied no image.',
            );
          }
          return;
        }
      } else {
        await _captureLinuxRegion(temporary.path);
      }
      await _process(temporary.path);
    } catch (error) {
      if (mounted) setState(() => _error = 'Screen capture failed: $error');
    } finally {
      if (await temporary.exists()) await temporary.delete();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _saveWindowsClipboardImage(
    String outputPath, {
    bool wait = false,
  }) async {
    final escapedPath = outputPath.replaceAll("'", "''");
    final script =
        '''
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
\$output = '$escapedPath'
\$deadline = [DateTime]::UtcNow.AddSeconds(${wait ? 30 : 0})
do {
  \$image = [System.Windows.Forms.Clipboard]::GetImage()
  if (\$null -ne \$image) {
    try {
      \$image.Save(\$output, [System.Drawing.Imaging.ImageFormat]::Png)
      exit 0
    } finally {
      \$image.Dispose()
    }
  }
  if (-not $wait) { break }
  Start-Sleep -Milliseconds 200
} while ([DateTime]::UtcNow -lt \$deadline)
exit 4
''';
    final encoded = base64Encode(utf8.encode(script));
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

  Future<bool> _captureWindowsRegion(String outputPath) async {
    final escapedPath = outputPath.replaceAll("'", "''");
    final script =
        '''
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class FilarithmWindow {
  [DllImport("user32.dll")] public static extern bool ShowWindowAsync(IntPtr hWnd, int nCmdShow);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
}
"@
\$output = '$escapedPath'
\$owner = Get-Process -Id $pid
\$handle = \$owner.MainWindowHandle
[FilarithmWindow]::ShowWindowAsync(\$handle, 6) | Out-Null
Start-Sleep -Milliseconds 350
Start-Process 'ms-screenclip:'
\$deadline = [DateTime]::UtcNow.AddSeconds(30)
do {
  \$image = [System.Windows.Forms.Clipboard]::GetImage()
  if (\$null -ne \$image) {
    try {
      \$image.Save(\$output, [System.Drawing.Imaging.ImageFormat]::Png)
      [FilarithmWindow]::ShowWindowAsync(\$handle, 9) | Out-Null
      [FilarithmWindow]::SetForegroundWindow(\$handle) | Out-Null
      exit 0
    } finally {
      \$image.Dispose()
    }
  }
  Start-Sleep -Milliseconds 200
} while ([DateTime]::UtcNow -lt \$deadline)
[FilarithmWindow]::ShowWindowAsync(\$handle, 9) | Out-Null
[FilarithmWindow]::SetForegroundWindow(\$handle) | Out-Null
exit 4
''';
    final encoded = base64Encode(utf8.encode(script));
    try {
      final existing = File(outputPath);
      if (await existing.exists()) await existing.delete();
      await Process.start('powershell.exe', [
        '-NoProfile',
        '-NonInteractive',
        '-STA',
        '-EncodedCommand',
        encoded,
      ], mode: ProcessStartMode.detached);
      final deadline = DateTime.now().add(const Duration(seconds: 35));
      while (DateTime.now().isBefore(deadline)) {
        if (await File(outputPath).exists()) return true;
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      return false;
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

  Future<void> _process(String path) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await _service.recognizeDetailed(
        path,
        options: OcrPreprocessOptions(
          rotationDegrees: _rotationDegrees.toDouble(),
          cropLeft: _cropPercent,
          cropTop: _cropPercent,
          cropRight: _cropPercent,
          cropBottom: _cropPercent,
          perspectiveTopInset: _perspectiveInset,
          contrast: _contrast,
        ),
      );
      if (!mounted) return;
      setState(() {
        _estimate = _postProcessor.parse(
          result.text,
          sampledHexColors: result.sampledHexColors,
        );
        _confirmed = false;
      });
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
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
    required this.confirmed,
    required this.onConfirmed,
    super.key,
  });

  final OcrEstimate estimate;
  final bool confirmed;
  final VoidCallback onConfirmed;

  @override
  State<_ResultCard> createState() => _ResultCardState();
}

class _ResultCardState extends State<_ResultCard> {
  late final TextEditingController _duration;
  late final List<TextEditingController> _weights;
  late final List<TextEditingController> _colors;
  late final List<TextEditingController> _spoolPrices;
  late final TextEditingController _electricityRate;
  late final TextEditingController _laborRate;
  late final TextEditingController _machineRate;
  late final TextEditingController _printerWatts;
  late final TextEditingController _failurePercent;
  late final TextEditingController _marginPercent;
  late final TextEditingController _batchQuantity;
  late final TextEditingController _vatPercent;
  late final TextEditingController _minimumOrder;
  late final TextEditingController _setupMinutes;
  late final TextEditingController _finishingMinutes;
  late final TextEditingController _unitPackaging;
  late final TextEditingController _orderPackaging;
  late final TextEditingController _shipping;
  String? _validation;
  PriceBreakdown? _scanPrice;

  @override
  void initState() {
    super.initState();
    final seconds = widget.estimate.durationSeconds;
    _duration = TextEditingController(
      text: seconds == null
          ? ''
          : '${(seconds ~/ 3600).toString().padLeft(2, '0')}:${((seconds % 3600) ~/ 60).toString().padLeft(2, '0')}:${(seconds % 60).toString().padLeft(2, '0')}',
    );
    _weights = [
      for (final weight in widget.estimate.weightsMg)
        TextEditingController(text: (weight / 1000).toStringAsFixed(2)),
    ];
    _colors = [
      for (var index = 0; index < _weights.length; index++)
        TextEditingController(
          text: index < widget.estimate.materials.length
              ? widget.estimate.materials[index].colorHex ??
                    widget.estimate.materials[index].colorName ??
                    ''
              : '',
        ),
    ];
    _spoolPrices = [
      for (var index = 0; index < _weights.length; index++)
        TextEditingController(text: '80'),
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
    for (final controller in [..._weights, ..._colors, ..._spoolPrices]) {
      controller.dispose();
    }
    for (final controller in [
      _electricityRate,
      _laborRate,
      _machineRate,
      _printerWatts,
      _failurePercent,
      _marginPercent,
      _batchQuantity,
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
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  'Confirm detected values',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const Spacer(),
                Chip(
                  avatar: Icon(
                    widget.confirmed
                        ? Icons.verified_outlined
                        : Icons.warning_amber,
                    size: 17,
                  ),
                  label: Text(
                    widget.confirmed ? 'Confirmed' : 'Confirmation required',
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _duration,
              decoration: const InputDecoration(
                labelText: 'Confirmed print time',
                hintText: 'HH:MM:SS',
              ),
              onChanged: (_) {
                if (_scanPrice != null) _recalculatePrice(showError: false);
              },
            ),
            const SizedBox(height: 12),
            for (var index = 0; index < _weights.length; index++) ...[
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _weights[index],
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: InputDecoration(
                        labelText: _isCrealityTotal(index)
                            ? 'Total filament'
                            : 'Tool ${index + 1} filament',
                        suffixText: 'g',
                      ),
                      onChanged: (_) {
                        if (_scanPrice != null) {
                          _recalculatePrice(showError: false);
                        }
                      },
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _colors[index],
                      decoration: const InputDecoration(
                        labelText: 'Color / hex (optional)',
                        hintText: 'Black or #101010',
                      ),
                      onChanged: (_) {
                        if (_scanPrice != null) {
                          _recalculatePrice(showError: false);
                        }
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _spoolPrices[index],
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(
                  labelText: 'This color spool price',
                  prefixText: 'AED ',
                  suffixText: '/ kg',
                ),
                onChanged: (_) {
                  if (_scanPrice != null) {
                    _recalculatePrice(showError: false);
                  }
                },
              ),
              const SizedBox(height: 12),
            ],
            OutlinedButton.icon(
              onPressed: _addMaterialRow,
              icon: const Icon(Icons.add_circle_outline),
              label: const Text('Add another color / spool'),
            ),
            if (_hasCrealityTotal)
              const Text(
                'Creality Line Type rows detected: the total above is used once; row weights are not separate spools.',
                style: TextStyle(color: Colors.white70),
              ),
            if (_weights.isEmpty)
              const Text(
                'No filament weight was recognized. Scan again or use manual entry.',
                style: TextStyle(color: Colors.redAccent),
              ),
            if (widget.estimate.sampledHexColors.isNotEmpty)
              Text(
                'Sampled swatches: ${widget.estimate.sampledHexColors.join(', ')}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            if (_validation != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                  _validation!,
                  style: const TextStyle(color: Colors.redAccent),
                ),
              ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: widget.confirmed ? null : _confirm,
              icon: const Icon(Icons.check_circle_outline),
              label: const Text('Confirm and calculate price'),
            ),
            if (_scanPrice != null) ...[
              const SizedBox(height: 18),
              _ScanPriceCard(breakdown: _scanPrice!),
              const SizedBox(height: 8),
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: const Text('Adjust quick-price assumptions'),
                subtitle: const Text(
                  'Change these values and the scanned price updates instantly.',
                ),
                children: [
                  Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    children: [
                      _pricingField(
                        _batchQuantity,
                        'Batch quantity',
                        'finished units',
                        integer: true,
                      ),
                      _pricingField(
                        _electricityRate,
                        'Electricity',
                        'AED / kWh',
                      ),
                      _pricingField(_laborRate, 'Labour rate', 'AED / hour'),
                      _pricingField(_machineRate, 'Machine rate', 'AED / hour'),
                      _pricingField(_printerWatts, 'Printer power', 'W'),
                      _pricingField(_failurePercent, 'Failure allowance', '%'),
                      _pricingField(_marginPercent, 'Target margin', '%'),
                      _pricingField(_vatPercent, 'UAE VAT', '%'),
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
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: _resetPricingDefaults,
                      icon: const Icon(Icons.restart_alt),
                      label: const Text('Reset defaults'),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 16),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('Recognized text'),
              children: [
                SelectableText(
                  widget.estimate.rawText,
                  style: const TextStyle(fontFamily: 'monospace'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _confirm() {
    final validClock = RegExp(r'^\d{1,3}:\d{2}:\d{2}$')
        .hasMatch(_duration.text.trim());
    if (!validClock || _weights.isEmpty) {
      setState(
        () => _validation = 'Enter a valid time and at least one weight.',
      );
      return;
    }
    for (var index = 0; index < _weights.length; index++) {
      final weight = double.tryParse(_weights[index].text.trim());
      if (weight == null || weight < 0) {
        setState(
          () =>
              _validation = 'Tool ${index + 1} needs a valid filament weight.',
        );
        return;
      }
    }
    try {
      if (!_recalculatePrice()) return;
    } catch (error) {
      setState(() => _validation = error.toString());
      return;
    }
    widget.onConfirmed();
  }

  void _addMaterialRow() {
    setState(() {
      _weights.add(TextEditingController());
      _colors.add(TextEditingController());
      _spoolPrices.add(TextEditingController(text: '80'));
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
          if (_scanPrice != null) _recalculatePrice(showError: false);
        },
      ),
    );
  }

  bool _recalculatePrice({bool showError = true}) {
    try {
      final price = const ScanPriceEstimator().calculate(
        estimate: widget.estimate,
        durationSeconds: _parseDuration(_duration.text.trim()),
        weightsGrams: [
          for (final controller in _weights)
            double.parse(controller.text.trim()),
        ],
        colors: [
          for (final controller in _colors)
            controller.text.trim().isEmpty
                ? 'Default PLA spool'
                : controller.text.trim(),
        ],
        pricing: ScanPricingInputs(
          spoolPriceMicrosPerKg: _micros(_spoolPrices.first, 'Spool price'),
          spoolPricesMicrosPerKgByTool: [
            for (var index = 0; index < _spoolPrices.length; index++)
              _micros(_spoolPrices[index], 'Tool ${index + 1} spool price'),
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
          batchQuantity: _integer(_batchQuantity, 'Batch quantity'),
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
      if (!mounted) return false;
      setState(() {
        _validation = null;
        _scanPrice = price;
      });
      return true;
    } catch (error) {
      if (showError && mounted) setState(() => _validation = error.toString());
      return false;
    }
  }

  void _resetPricingDefaults() {
    for (final controller in _spoolPrices) {
      controller.text = '80';
    }
    _electricityRate.text = '0.30';
    _laborRate.text = '30';
    _machineRate.text = '5';
    _printerWatts.text = '200';
    _failurePercent.text = '5';
    _marginPercent.text = '40';
    _batchQuantity.text = '1';
    _vatPercent.text = '0';
    _minimumOrder.text = '0';
    _setupMinutes.text = '0';
    _finishingMinutes.text = '0';
    _unitPackaging.text = '0';
    _orderPackaging.text = '0';
    _shipping.text = '0';
    _recalculatePrice();
  }

  int _micros(TextEditingController controller, String label) {
    final value = double.tryParse(controller.text.trim());
    if (value == null || value < 0) {
      throw FormatException('$label must be a non-negative number.');
    }
    return (value * 1000000).round();
  }

  int _integer(TextEditingController controller, String label) {
    final value = int.tryParse(controller.text.trim());
    if (value == null || value < 0) {
      throw FormatException('$label must be a non-negative whole number.');
    }
    return value;
  }

  int _basisPoints(TextEditingController controller, String label) {
    final value = double.tryParse(controller.text.trim());
    if (value == null || value < 0 || value >= 100) {
      throw FormatException('$label must be between 0 and 99.99%.');
    }
    return (value * 100).round();
  }

  int? _parseDuration(String value) {
    final match = RegExp(r'^(\d{1,3}):(\d{2}):(\d{2})$').firstMatch(value);
    if (match == null) return null;
    return int.parse(match.group(1)!) * 3600 +
        int.parse(match.group(2)!) * 60 +
        int.parse(match.group(3)!);
  }

  bool _isCrealityTotal(int index) =>
      index < widget.estimate.materials.length &&
      widget.estimate.materials[index].provenance == 'creality preview total';

  bool get _hasCrealityTotal => widget.estimate.materials.any(
    (material) => material.provenance == 'creality preview total',
  );
}

class _ScanPriceCard extends StatelessWidget {
  const _ScanPriceCard({required this.breakdown});

  final PriceBreakdown breakdown;

  @override
  Widget build(BuildContext context) {
    String money(int micros) => (micros / 1000000).toStringAsFixed(2);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF123C3B),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: const Color(0xFF27D3C2).withValues(alpha: .5),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.sell_outlined, color: Color(0xFF65E7D7)),
              const SizedBox(width: 8),
              Text(
                'Estimated selling price',
                style: Theme.of(context).textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.w800),
              ),
              const Spacer(),
              Text(
                '${money(breakdown.finalPriceMicros)} AED',
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                  color: const Color(0xFF65E7D7),
                  fontWeight: FontWeight.w900,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'Per-color spool prices, batch quantity, VAT, minimum order and delivery costs are included from the quick-price settings below.',
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: Colors.white70),
          ),
          const SizedBox(height: 10),
          Text(
            'Cost ${money(breakdown.totalCostMicros)} AED · Profit ${money(breakdown.netProfitMicros)} AED · Material ${money(breakdown.materialMicros)} AED',
            style: const TextStyle(color: Colors.white),
          ),
          const SizedBox(height: 4),
          Text(
            'Units ${breakdown.finishedUnits} · Print time ${breakdown.totalDurationSeconds ~/ 3600}h ${((breakdown.totalDurationSeconds % 3600) ~/ 60).toString().padLeft(2, '0')}m · VAT ${money(breakdown.taxMicros)} AED',
            style: const TextStyle(color: Colors.white),
          ),
          const SizedBox(height: 4),
          Text(
            breakdown.minimumFloorApplied
                ? 'Minimum order floor applied: ${money(breakdown.minimumFloorAdjustmentMicros)} AED.'
                : 'For saved quotes, use Price calculator to add hardware extras and export a PDF.',
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: Colors.white60),
          ),
        ],
      ),
    );
  }
}
