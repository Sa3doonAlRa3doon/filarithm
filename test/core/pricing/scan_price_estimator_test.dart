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
}
