import 'dart:convert';

import 'package:drift/native.dart';
import 'package:filarithm/core/database/app_database.dart';
import 'package:filarithm/core/sync/sync_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase source;
  late AppDatabase destination;

  setUp(() {
    source = AppDatabase.forTesting(NativeDatabase.memory());
    destination = AppDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await source.close();
    await destination.close();
  });

  test('merges new rows without deleting destination-only data', () async {
    await source
        .into(source.materialProfiles)
        .insert(
          MaterialProfilesCompanion.insert(
            id: 'pink',
            name: 'Pink PLA',
            materialType: 'PLA',
            colorHex: '#FF69B4',
            spoolPriceMicros: 100000000,
            nominalMassMg: 1000000,
          ),
        );
    await destination
        .into(destination.materialProfiles)
        .insert(
          MaterialProfilesCompanion.insert(
            id: 'black',
            name: 'Black PLA',
            materialType: 'PLA',
            colorHex: '#101010',
            spoolPriceMicros: 90000000,
            nominalMassMg: 1000000,
          ),
        );

    final package = await SyncService(source).createPackage();
    final summary = await SyncService(destination).mergePackage(package);

    expect(summary.added, greaterThanOrEqualTo(1));
    expect(
      (await destination.select(destination.materialProfiles).get()).map(
        (row) => row.id,
      ),
      containsAll(<String>['pink', 'black']),
    );
  });

  test('rejects tampered sync packages before touching local data', () async {
    final service = SyncService(source);
    final root =
        jsonDecode(await service.createPackage()) as Map<String, dynamic>;
    root['createdAt'] = 'tampered';

    expect(
      () => SyncService(destination).mergePackage(jsonEncode(root)),
      throwsFormatException,
    );
    expect(
      await destination.select(destination.materialProfiles).get(),
      isEmpty,
    );
  });
}
