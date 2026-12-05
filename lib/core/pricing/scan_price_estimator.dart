import '../domain/pricing_models.dart';
import '../domain/print_project.dart';
import '../ocr/ocr_post_processor.dart';
import 'pricing_engine.dart';

/// Conservative offline defaults used when a scan has not been linked to a
/// saved printer/material profile yet. The full calculator can replace these
/// assumptions with the user's own rates.
class ScanPricingDefaults {
  const ScanPricingDefaults._();

  static const spoolPriceMicrosPerKg = 80000000; // AED 80 / kg
  static const electricityRateMicrosPerKwh = 300000; // AED 0.30 / kWh
  static const laborRateMicrosPerHour = 30000000; // AED 30 / hour
  static const machineRateMicrosPerHour = 5000000; // AED 5 / hour
  static const printerWatts = 200;
  static const failureAllowanceBasisPoints = 500; // 5%
  static const targetMarginBasisPoints = 4000; // 40%
}

class ScanPricingInputs {
  const ScanPricingInputs({
    required this.spoolPriceMicrosPerKg,
    required this.electricityRateMicrosPerKwh,
    required this.laborRateMicrosPerHour,
    required this.machineRateMicrosPerHour,
    required this.printerWatts,
    required this.failureAllowanceBasisPoints,
    required this.targetMarginBasisPoints,
    this.spoolPricesMicrosPerKgByTool = const [],
    this.batchQuantity = 1,
    this.plateRuns = 1,
    this.taxBasisPoints = 0,
    this.minimumOrderMicros = 0,
    this.setupLaborMinutes = 0,
    this.perUnitFinishingMinutes = 0,
    this.perUnitPackagingMicros = 0,
    this.orderPackagingMicros = 0,
    this.shippingMicros = 0,
  });

  const ScanPricingInputs.defaults()
    : spoolPriceMicrosPerKg = ScanPricingDefaults.spoolPriceMicrosPerKg,
      electricityRateMicrosPerKwh =
          ScanPricingDefaults.electricityRateMicrosPerKwh,
      laborRateMicrosPerHour = ScanPricingDefaults.laborRateMicrosPerHour,
      machineRateMicrosPerHour = ScanPricingDefaults.machineRateMicrosPerHour,
      printerWatts = ScanPricingDefaults.printerWatts,
      failureAllowanceBasisPoints =
          ScanPricingDefaults.failureAllowanceBasisPoints,
      targetMarginBasisPoints = ScanPricingDefaults.targetMarginBasisPoints,
      spoolPricesMicrosPerKgByTool = const [],
      batchQuantity = 1,
      plateRuns = 1,
      taxBasisPoints = 0,
      minimumOrderMicros = 0,
      setupLaborMinutes = 0,
      perUnitFinishingMinutes = 0,
      perUnitPackagingMicros = 0,
      orderPackagingMicros = 0,
      shippingMicros = 0;

  final int spoolPriceMicrosPerKg;
  final int electricityRateMicrosPerKwh;
  final int laborRateMicrosPerHour;
  final int machineRateMicrosPerHour;
  final int printerWatts;
  final int failureAllowanceBasisPoints;
  final int targetMarginBasisPoints;

  /// Optional per-color spool prices. When empty, the shared default above is
  /// used for every scanned tool.
  final List<int> spoolPricesMicrosPerKgByTool;
  final int batchQuantity;
  final int plateRuns;
  final int taxBasisPoints;
  final int minimumOrderMicros;
  final int setupLaborMinutes;
  final int perUnitFinishingMinutes;
  final int perUnitPackagingMicros;
  final int orderPackagingMicros;
  final int shippingMicros;
}

class ScanPriceEstimator {
  const ScanPriceEstimator();

  PriceBreakdown calculate({
    required OcrEstimate estimate,
    required List<double> weightsGrams,
    required List<String> colors,
    int? durationSeconds,
    ScanPricingInputs pricing = const ScanPricingInputs.defaults(),
  }) {
    if (weightsGrams.isEmpty) {
      throw const FormatException('A scan needs at least one filament weight.');
    }
    if (weightsGrams.length != colors.length) {
      throw const FormatException('Each scanned filament needs a color value.');
    }
    if (pricing.spoolPricesMicrosPerKgByTool.isNotEmpty &&
        pricing.spoolPricesMicrosPerKgByTool.length != weightsGrams.length) {
      throw const FormatException(
        'Each scanned filament needs its own spool price or leave per-color prices empty.',
      );
    }
    if (pricing.batchQuantity < 1) {
      throw const FormatException('Units per plate must be at least 1.');
    }
    if (pricing.plateRuns < 1) {
      throw const FormatException('Print runs must be at least 1.');
    }
    final nonNegativeInputs = <int>[
      ...pricing.spoolPricesMicrosPerKgByTool,
      pricing.spoolPriceMicrosPerKg,
      pricing.taxBasisPoints,
      pricing.minimumOrderMicros,
      pricing.setupLaborMinutes,
      pricing.perUnitFinishingMinutes,
      pricing.perUnitPackagingMicros,
      pricing.orderPackagingMicros,
      pricing.shippingMicros,
    ];
    if (nonNegativeInputs.any((value) => value < 0)) {
      throw const FormatException('Scan pricing inputs cannot be negative.');
    }
    if (pricing.taxBasisPoints > 10000) {
      throw const FormatException('VAT must be between 0% and 100%.');
    }
    final seconds = durationSeconds ?? estimate.durationSeconds;
    if (seconds == null || seconds <= 0) {
      throw const FormatException('A scan needs a valid print time.');
    }

    final materials = <MaterialConsumption>[];
    final profiles = <String, MaterialProfile>{};
    for (var index = 0; index < weightsGrams.length; index++) {
      final grams = weightsGrams[index];
      if (!grams.isFinite || grams < 0) {
        throw const FormatException('Scanned filament grams must be valid.');
      }
      final profileId = 'scan-tool-$index';
      final color = colors[index].trim().isEmpty
          ? 'Default PLA spool'
          : colors[index].trim();
      profiles[profileId] = MaterialProfile(
        id: profileId,
        name: color,
        materialType: 'PLA',
        colorHex: _colorHex(color),
        spoolPriceMicros: pricing.spoolPricesMicrosPerKgByTool.isEmpty
            ? pricing.spoolPriceMicrosPerKg
            : pricing.spoolPricesMicrosPerKgByTool[index],
        nominalMassMg: 1000000,
      );
      materials.add(
        MaterialConsumption(
          toolIndex: index,
          reportedTotalMassMg: (grams * 1000).round(),
          materialProfileId: profileId,
          colorName: color,
          colorHex: _colorHex(color),
          confidenceBasisPoints: 10000,
          source: ValueSource.ocr,
        ),
      );
    }

    final project = ParsedPrintProject(
      sourceName: 'Camera scan',
      slicer: SlicerKind.unknown,
      confidenceBasisPoints: estimate.confidenceBasisPoints,
      plates: [
        PlateEstimate(
          id: 'scan-plate',
          name: 'Scanned print',
          durationSeconds: seconds,
          unitsPerRun: pricing.batchQuantity,
          plateRuns: pricing.plateRuns,
          materials: materials,
          durationProvenanceKey: estimate.durationProvenance,
        ),
      ],
    );
    return PricingEngine().calculate(
      PricingInput(
        project: project,
        materialProfiles: profiles,
        printer: PrinterProfile(
          id: 'scan-default-printer',
          name: 'Default printer',
          watts: pricing.printerWatts,
          machineRateMicrosPerHour: pricing.machineRateMicrosPerHour,
        ),
        settings: PricingSettings(
          electricityRateMicrosPerKwh: pricing.electricityRateMicrosPerKwh,
          laborRateMicrosPerHour: pricing.laborRateMicrosPerHour,
          failureAllowanceBasisPoints: pricing.failureAllowanceBasisPoints,
          targetMarginBasisPoints: pricing.targetMarginBasisPoints,
          platformFeeBasisPoints: 0,
          platformFixedFeeMicros: 0,
          taxBasisPoints: pricing.taxBasisPoints,
          minimumOrderMicros: pricing.minimumOrderMicros,
        ),
        setupLaborMinutes: pricing.setupLaborMinutes,
        perUnitFinishingMinutes: pricing.perUnitFinishingMinutes,
        perUnitPackagingMicros: pricing.perUnitPackagingMicros,
        orderPackagingMicros: pricing.orderPackagingMicros,
        shippingMicros: pricing.shippingMicros,
      ),
    );
  }

  String _colorHex(String value) {
    final normalized = value.trim().toLowerCase();
    if (RegExp(r'^#[0-9a-f]{6}$').hasMatch(normalized)) {
      return normalized.toUpperCase();
    }
    const colors = <String, String>{
      'black': '#111111',
      'white': '#F5F5F5',
      'red': '#D32F2F',
      'green': '#2E7D32',
      'blue': '#1565C0',
      'yellow': '#FBC02D',
      'orange': '#EF6C00',
      'purple': '#7B1FA2',
      'pink': '#EC407A',
      'magenta': '#D81B60',
      'cyan': '#00ACC1',
      'teal': '#00897B',
      'brown': '#795548',
      'grey': '#757575',
      'gray': '#757575',
      'silver': '#BDBDBD',
      'gold': '#D4AF37',
      'beige': '#D7CCC8',
      'transparent': '#888888',
      'clear': '#888888',
    };
    return colors[normalized] ?? '#888888';
  }
}
