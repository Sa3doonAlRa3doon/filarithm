import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' show Value;
import 'package:uuid/uuid.dart';

import '../backup/backup_service.dart';
import '../database/app_database.dart';

/// Conflict-aware device sync built on the existing verified backup format.
///
/// A sync package is intentionally just a signed-by-hash JSON file. It can be
/// moved through USB, OneDrive, Google Drive, email, or a shared folder
/// without giving Filarithm an account or a cloud server. Import merges rows by
/// primary key and timestamp; it never deletes a row that exists only locally.
class SyncService {
  const SyncService(this.database);

  static const format = 'filarithm-sync';
  static const schemaVersion = 2;
  static const deviceIdKey = 'sync.deviceId';

  final AppDatabase database;

  Future<String> deviceId() async {
    final existing = await (database.select(
      database.appSettings,
    )..where((row) => row.key.equals(deviceIdKey))).getSingleOrNull();
    if (existing != null && existing.valueJson.isNotEmpty) {
      try {
        final decoded = jsonDecode(existing.valueJson);
        if (decoded is String && decoded.isNotEmpty) return decoded;
      } catch (_) {
        if (existing.valueJson.isNotEmpty) return existing.valueJson;
      }
    }
    final generated = const Uuid().v4();
    await database
        .into(database.appSettings)
        .insertOnConflictUpdate(
          AppSettingsCompanion.insert(
            key: deviceIdKey,
            valueJson: jsonEncode(generated),
            updatedAt: Value(DateTime.now().toUtc()),
          ),
        );
    return generated;
  }

  Future<String> createPackage() async {
    final backup = jsonDecode(
      await BackupService(database).createBackup(),
    ) as Map<String, dynamic>;
    final payload = Map<String, dynamic>.from(backup['payload'] as Map);
    final envelope = <String, dynamic>{
      'format': format,
      'schemaVersion': schemaVersion,
      'deviceId': await deviceId(),
      'createdAt': DateTime.now().toUtc().toIso8601String(),
      'payload': payload,
    };
    return const JsonEncoder.withIndent('  ')
        .convert({...envelope, 'sha256': _digest(envelope)});
  }

  Future<SyncMergeSummary> mergePackage(String source) async {
    final root = jsonDecode(source) as Map<String, dynamic>;
    if (root['format'] != format || root['schemaVersion'] != schemaVersion) {
      throw const FormatException(
        'This is not a supported Filarithm sync package.',
      );
    }
    final expected = root['sha256'];
    final envelope = Map<String, dynamic>.from(root)..remove('sha256');
    final actual = _digest(envelope);
    if (expected is! String || expected != actual) {
      throw const FormatException('Sync package SHA-256 verification failed.');
    }
    final incomingPayload = Map<String, dynamic>.from(root['payload'] as Map);
    final localRoot = jsonDecode(
      await BackupService(database).createBackup(),
    ) as Map<String, dynamic>;
    final localPayload = Map<String, dynamic>.from(localRoot['payload'] as Map);
    final summary = _SyncCounters();

    for (final key in _rowCollections) {
      final localRows = _rows(localPayload[key]);
      final incomingRows = _rows(incomingPayload[key]);
      localPayload[key] = _mergeRows(
        localRows,
        incomingRows,
        key: key,
        counters: summary,
      );
    }
    // Backup metadata describes a file, not workshop state. Recreate it on
    // this device instead of synchronizing stale hashes between devices.
    localPayload['backupMetadata'] = <Map<String, dynamic>>[];
    localPayload['createdAt'] = DateTime.now().toUtc().toIso8601String();

    final payloadDigest = _digest(localPayload);
    final mergedBackup = jsonEncode({
      'format': 'filarithm-backup',
      'sha256': payloadDigest,
      'payload': localPayload,
    });
    await BackupService(database).restoreBackup(mergedBackup);
    return summary.toSummary(await deviceId(), root['deviceId'] as String?);
  }

  static const _rowCollections = [
    'materials',
    'spools',
    'printers',
    'customers',
    'quotes',
    'quoteRevisions',
    'jobs',
    'printAttempts',
    'inventoryTransactions',
    'marketplacePresets',
    'businessProfiles',
    'settings',
  ];

  static List<Map<String, dynamic>> _rows(Object? value) =>
      (value as List<dynamic>? ?? const [])
          .map((row) => Map<String, dynamic>.from(row as Map))
          .toList();

  static List<Map<String, dynamic>> _mergeRows(
    List<Map<String, dynamic>> localRows,
    List<Map<String, dynamic>> incomingRows, {
    required String key,
    required _SyncCounters counters,
  }) {
    final merged = <String, Map<String, dynamic>>{
      for (final row in localRows) _rowKey(row): row,
    };
    for (final incoming in incomingRows) {
      final id = _rowKey(incoming);
      final local = merged[id];
      if (local == null) {
        merged[id] = incoming;
        counters.added++;
        continue;
      }
      if (key == 'settings' && id == deviceIdKey) {
        counters.keptLocal++;
        continue;
      }
      if (jsonEncode(local) == jsonEncode(incoming)) continue;
      counters.conflicts++;
      final localStamp = _stamp(local);
      final incomingStamp = _stamp(incoming);
      final incomingWins =
          incomingStamp.isAfter(localStamp) ||
          (incomingStamp.isAtSameMomentAs(localStamp) &&
              _digest(incoming).compareTo(_digest(local)) > 0);
      if (incomingWins) {
        merged[id] = incoming;
        counters.updated++;
      } else {
        counters.keptLocal++;
      }
    }
    final result = merged.values.toList()
      ..sort((a, b) => _rowKey(a).compareTo(_rowKey(b)));
    return result;
  }

  static String _rowKey(Map<String, dynamic> row) =>
      (row['id'] ?? row['key'] ?? _digest(row)).toString();

  static DateTime _stamp(Map<String, dynamic> row) {
    for (final key in ['updatedAt', 'createdAt']) {
      final value = row[key];
      if (value is String) {
        final parsed = DateTime.tryParse(value);
        if (parsed != null) return parsed.toUtc();
      }
    }
    return DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
  }

  static String _digest(Object value) =>
      sha256.convert(utf8.encode(jsonEncode(value))).toString();
}

class _SyncCounters {
  int added = 0;
  int updated = 0;
  int keptLocal = 0;
  int conflicts = 0;

  SyncMergeSummary toSummary(String localDeviceId, String? sourceDeviceId) =>
      SyncMergeSummary(
        added: added,
        updated: updated,
        keptLocal: keptLocal,
        conflicts: conflicts,
        localDeviceId: localDeviceId,
        sourceDeviceId: sourceDeviceId,
      );
}

class SyncMergeSummary {
  const SyncMergeSummary({
    required this.added,
    required this.updated,
    required this.keptLocal,
    required this.conflicts,
    required this.localDeviceId,
    required this.sourceDeviceId,
  });

  final int added;
  final int updated;
  final int keptLocal;
  final int conflicts;
  final String localDeviceId;
  final String? sourceDeviceId;

  bool get changed => added > 0 || updated > 0;

  String get message =>
      'Sync merged $added new rows, $updated updates, and kept $keptLocal local rows ($conflicts conflicts resolved).';
}
