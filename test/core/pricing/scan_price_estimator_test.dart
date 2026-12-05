import 'package:filarithm/core/ocr/ocr_post_processor.dart';
import 'package:filarithm/core/pricing/scan_price_estimator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('turns scanned time and grams into a selling price', () {
    const estimate = OcrEstimate(
      rawText: 'Printing Time: 2h 00m Filament WT: 100 g',
      durationSeconds: 7200,
      weightsMg: [100000],
      confidenceBasisPoints: 9200,
    );

    final result = const ScanPriceEstimator().calculate(
      estimate: estimate,
      durationSeconds: 7200,
      weightsGrams: [100],
      colors: ['pink'],
    );

    expect(result.materialMicros, 8000000);
    expect(result.totalCostMicros, greaterThan(result.materialMicros));
    expect(result.finalPriceMicros, greaterThan(result.totalCostMicros));
    expect(result.finalPriceMicros, 31710000);
  });

  test('allows an unknown scanned color to use the default spool', () {
    const estimate = OcrEstimate(
      rawText: 'Printing Time: 1h Filament WT: 10 g',
      durationSeconds: 3600,
      weightsMg: [10000],
      confidenceBasisPoints: 9200,
    );

    final result = const ScanPriceEstimator().calculate(
      estimate: estimate,
      weightsGrams: [10],
      colors: [''],
    );

    expect(result.materialMicros, 800000);
    expect(result.finalPriceMicros, greaterThan(0));
  });

  test('honors quick-price assumption overrides', () {
    const estimate = OcrEstimate(
      rawText: 'Printing Time: 1h Filament WT: 100 g',
      durationSeconds: 3600,
      weightsMg: [100000],
      confidenceBasisPoints: 9200,
    );

    final result = const ScanPriceEstimator().calculate(
      estimate: estimate,
      weightsGrams: [100],
      colors: ['black'],
      pricing: ScanPricingInputs(
        spoolPriceMicrosPerKg: 100000000,
        electricityRateMicrosPerKwh: 300000,
        laborRateMicrosPerHour: 30000000,
        machineRateMicrosPerHour: 5000000,
        printerWatts: 200,
        failureAllowanceBasisPoints: 500,
        targetMarginBasisPoints: 5000,
      ),
    );

    expect(result.materialMicros, 10000000);
    expect(result.effectiveMarginBasisPoints, 5000);
  });

  test(
    'prices each scanned color and applies batch, packaging, VAT and floor',
    () {
      const estimate = OcrEstimate(
        rawText: 'Printing Time: 1h Filament Wt: 20 g 10 g',
        durationSeconds: 3600,
        weightsMg: [20000, 10000],
        confidenceBasisPoints: 9200,
      );

      final result = const ScanPriceEstimator().calculate(
        estimate: estimate,
        weightsGrams: [20, 10],
        colors: ['pink', 'black'],
        pricing: ScanPricingInputs(
          spoolPriceMicrosPerKg: 80000000,
          spoolPricesMicrosPerKgByTool: [100000000, 90000000],
          electricityRateMicrosPerKwh: 300000,
          laborRateMicrosPerHour: 30000000,
          machineRateMicrosPerHour: 5000000,
          printerWatts: 200,
          failureAllowanceBasisPoints: 0,
          targetMarginBasisPoints: 0,
          batchQuantity: 3,
          taxBasisPoints: 500,
          minimumOrderMicros: 25000000,
          setupLaborMinutes: 10,
          perUnitFinishingMinutes: 2,
          perUnitPackagingMicros: 100000,
          orderPackagingMicros: 500000,
          shippingMicros: 1000000,
        ),
      );

      expect(result.materialMicros, 2900000);
      expect(result.finishedUnits, 3);
      expect(result.minimumFloorApplied, isTrue);
      expect(result.preTaxPriceMicros, 25000000);
      expect(result.taxMicros, 1250000);
      expect(result.finalPriceMicros, 26250000);
    },
  );
  test(
    'repeats material and print time for runs and counts units per plate',
    () {
      const estimate = OcrEstimate(
        rawText: '',
        durationSeconds: 3600,
        weightsMg: [20000],
        confidenceBasisPoints: 9200,
      );
      final price = const ScanPriceEstimator().calculate(
        estimate: estimate,
        weightsGrams: [20],
        colors: ['pink'],
        pricing: const ScanPricingInputs(
          spoolPriceMicrosPerKg: 100000000,
          electricityRateMicrosPerKwh: 500000,
          laborRateMicrosPerHour: 0,
          machineRateMicrosPerHour: 4000000,
          printerWatts: 200,
          failureAllowanceBasisPoints: 0,
          targetMarginBasisPoints: 0,
          batchQuantity: 4,
          plateRuns: 3,
          orderPackagingMicros: 500000,
        ),
      );
      expect(price.materialMicros, 6000000);
      expect(price.totalDurationSeconds, 10800);
      expect(price.totalPlateRuns, 3);
      expect(price.finishedUnits, 12);
      expect(price.machineMicros, 12000000);
      expect(price.packagingMicros, 500000);
      expect(price.finalPriceMicros, 18800000);
    },
  );
}
