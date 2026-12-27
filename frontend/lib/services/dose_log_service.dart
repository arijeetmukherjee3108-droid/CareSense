import 'dart:convert';
import 'dart:math';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:frontend/services/notification_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class AdherenceSummary {
  final int days;
  final int expectedDoses;
  final int takenDoses;
  final int skippedDoses;
  final int snoozedDoses;
  final int missedDoses;
  final double? adherencePercent;

  const AdherenceSummary({
    required this.days,
    required this.expectedDoses,
    required this.takenDoses,
    required this.skippedDoses,
    required this.snoozedDoses,
    required this.missedDoses,
    required this.adherencePercent,
  });
}

class DoseLogService {
  static const String storageKey = 'dose_logs';

  static String generateUuidV4() {
    final rng = Random.secure();
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }

  /// Formats a [DateTime] in local time as ISO-8601 WITH explicit timezone offset
  /// (e.g., `2026-12-27T08:00:00+05:30`).
  static String formatIsoWithOffset(DateTime dt) {
    final local = dt.toLocal();
    final offset = local.timeZoneOffset;
    final sign = offset.isNegative ? '-' : '+';
    final absOffset = offset.abs();
    final offH = absOffset.inHours.toString().padLeft(2, '0');
    final offM = (absOffset.inMinutes % 60).toString().padLeft(2, '0');

    final y = local.year.toString().padLeft(4, '0');
    final mo = local.month.toString().padLeft(2, '0');
    final d = local.day.toString().padLeft(2, '0');
    final h = local.hour.toString().padLeft(2, '0');
    final mi = local.minute.toString().padLeft(2, '0');
    final s = local.second.toString().padLeft(2, '0');
    return '$y-$mo-${d}T$h:$mi:$s$sign$offH:$offM';
  }

  static String localDateKey(DateTime dt) {
    final local = dt.toLocal();
    return '${local.year.toString().padLeft(4, '0')}-'
        '${local.month.toString().padLeft(2, '0')}-'
        '${local.day.toString().padLeft(2, '0')}';
  }

  static String? _safeCurrentUserId() {
    try {
      return FirebaseAuth.instance.currentUser?.uid;
    } catch (_) {
      return null;
    }
  }

  /// Always reloads SharedPreferences first so background isolate writes are visible.
  static Future<List<Map<String, dynamic>>> getDoseLogs({int? lastDays, DateTime? now}) async {
    final prefs = await SharedPreferences.getInstance();
    try {
      await prefs.reload();
    } catch (e) {
      debugPrint('SharedPreferences reload skipped: $e');
    }

    final raw = prefs.getString(storageKey) ?? '[]';
    final dynamic decoded = jsonDecode(raw);
    if (decoded is! List) return [];

    final List<Map<String, dynamic>> logs = decoded
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();

    List<Map<String, dynamic>> filtered = logs;
    if (lastDays != null && lastDays > 0) {
      final ref = (now ?? DateTime.now()).toLocal();
      final cutoff = DateTime(ref.year, ref.month, ref.day)
          .subtract(Duration(days: lastDays - 1));
      filtered = logs.where((log) {
        final ts = DateTime.tryParse((log['scheduled_for'] ?? log['logged_at'] ?? '').toString());
        if (ts == null) return false;
        final local = ts.toLocal();
        final day = DateTime(local.year, local.month, local.day);
        return !day.isBefore(cutoff);
      }).toList();
    }

    filtered.sort((a, b) {
      final ta = DateTime.tryParse((a['logged_at'] ?? '').toString()) ?? DateTime(1970);
      final tb = DateTime.tryParse((b['logged_at'] ?? '').toString()) ?? DateTime(1970);
      return tb.compareTo(ta);
    });

    return filtered;
  }

  /// Records a dose event using the locked DB-ready `dose_logs` schema.
  /// For non-`as_needed` slots, updates an existing log for the same
  /// `medication_id + slot + local date` when switching between `taken`/`skipped`/`snoozed`.
  static Future<Map<String, dynamic>> recordDoseLog({
    required String medicationId,
    required String slot,
    required String doseAmount,
    required String status,
    DateTime? scheduledFor,
    DateTime? loggedAt,
    String? userId,
    bool synced = false,
  }) async {
    assert(
      const {'morning', 'afternoon', 'evening', 'night', 'as_needed'}.contains(slot),
      'Invalid slot: $slot',
    );
    assert(
      const {'taken', 'skipped', 'snoozed'}.contains(status),
      'Invalid status: $status',
    );

    final prefs = await SharedPreferences.getInstance();
    try {
      await prefs.reload();
    } catch (e) {
      debugPrint('SharedPreferences reload skipped: $e');
    }

    final raw = prefs.getString(storageKey) ?? '[]';
    final List<Map<String, dynamic>> logs = [];
    final dynamic decoded = jsonDecode(raw);
    if (decoded is List) {
      for (final item in decoded) {
        if (item is Map) {
          logs.add(Map<String, dynamic>.from(item));
        }
      }
    }

    final DateTime logTime = (loggedAt ?? DateTime.now()).toLocal();
    final String? resolvedUserId = userId ?? _safeCurrentUserId();
    final String? scheduledForIso =
        slot == 'as_needed' || scheduledFor == null ? null : formatIsoWithOffset(scheduledFor);
    final String loggedAtIso = formatIsoWithOffset(logTime);

    int existingIndex = -1;
    if (slot != 'as_needed') {
      final targetDate = localDateKey(scheduledFor ?? logTime);
      for (int i = 0; i < logs.length; i++) {
        final existing = logs[i];
        if (existing['medication_id']?.toString() != medicationId) continue;
        if (existing['slot']?.toString() != slot) continue;
        final existingTs = DateTime.tryParse(
          (existing['scheduled_for'] ?? existing['logged_at'] ?? '').toString(),
        );
        if (existingTs != null && localDateKey(existingTs) == targetDate) {
          existingIndex = i;
          break;
        }
      }
    }

    final Map<String, dynamic> entry;
    if (existingIndex >= 0) {
      final prev = logs[existingIndex];
      entry = {
        'id': prev['id']?.toString().isNotEmpty == true
            ? prev['id'].toString()
            : generateUuidV4(),
        'medication_id': medicationId,
        'user_id': resolvedUserId ?? prev['user_id'],
        'scheduled_for': scheduledForIso ?? prev['scheduled_for'],
        'slot': slot,
        'dose_amount': doseAmount,
        'status': status,
        'logged_at': loggedAtIso,
        'synced': synced,
      };
      logs[existingIndex] = entry;
    } else {
      entry = {
        'id': generateUuidV4(),
        'medication_id': medicationId,
        'user_id': resolvedUserId,
        'scheduled_for': scheduledForIso,
        'slot': slot,
        'dose_amount': doseAmount,
        'status': status,
        'logged_at': loggedAtIso,
        'synced': synced,
      };
      logs.add(entry);
    }

    await prefs.setString(storageKey, jsonEncode(logs));
    return entry;
  }

  /// Pure deterministic adherence calculator over the last [days] days up to [now].
  /// Excludes `as_needed`, `unsupported_cadence`, and `needs_review` medications.
  static AdherenceSummary computeAdherenceSummary(
    List<dynamic> medications,
    List<dynamic> logs, {
    required int days,
    DateTime? now,
  }) {
    final DateTime refLocal = (now ?? DateTime.now()).toLocal();
    final DateTime today = DateTime(refLocal.year, refLocal.month, refLocal.day);
    final DateTime windowStart = today.subtract(Duration(days: days - 1));

    // Index latest status per (medication_id, localDate, slot)
    final Map<String, String> logStatusMap = {};
    int snoozedCount = 0;

    for (final rawLog in logs) {
      if (rawLog is! Map) continue;
      final slot = (rawLog['slot'] ?? '').toString();
      if (slot == 'as_needed') continue;
      final status = (rawLog['status'] ?? '').toString();
      final medId = (rawLog['medication_id'] ?? '').toString();
      final ts = DateTime.tryParse(
        (rawLog['scheduled_for'] ?? rawLog['logged_at'] ?? '').toString(),
      );
      if (ts == null) continue;
      final localTs = ts.toLocal();
      final day = DateTime(localTs.year, localTs.month, localTs.day);
      if (day.isBefore(windowStart) || day.isAfter(today)) continue;

      final key = '$medId|${localDateKey(day)}|$slot';
      if (!logStatusMap.containsKey(key)) {
        logStatusMap[key] = status;
      }
      if (status == 'snoozed') {
        snoozedCount++;
      }
    }

    int expectedDoses = 0;
    int takenDoses = 0;
    int skippedDoses = 0;

    for (final rawMed in medications) {
      if (rawMed is! Map) continue;
      final med = NotificationService.normalizeMedication(rawMed);
      if (med['schedule_type'] != 'daily') continue;

      final slotDoses = med['slot_doses'];
      if (slotDoses is! Map || slotDoses.isEmpty) continue;

      final startStr = med['start_date']?.toString();
      final parsedStart =
          (startStr != null && startStr.isNotEmpty) ? DateTime.tryParse(startStr) : null;
      if (parsedStart == null) continue;

      final localStart = parsedStart.toLocal();
      final medStart = DateTime(localStart.year, localStart.month, localStart.day);
      if (medStart.isAfter(today)) continue;

      final int? duration = med['duration_days'] is int
          ? med['duration_days'] as int
          : NotificationService.parseNullableDurationDays(med['duration_days']);

      final DateTime medEnd = (duration != null && duration > 0)
          ? medStart.add(Duration(days: duration - 1))
          : today;

      final DateTime effectiveStart = medStart.isAfter(windowStart) ? medStart : windowStart;
      final DateTime effectiveEnd = medEnd.isBefore(today) ? medEnd : today;
      if (effectiveStart.isAfter(effectiveEnd)) continue;

      final medId = med['id'].toString();
      for (DateTime day = effectiveStart;
          !day.isAfter(effectiveEnd);
          day = day.add(const Duration(days: 1))) {
        final dateKey = localDateKey(day);
        for (final slot in slotDoses.keys) {
          expectedDoses++;
          final status = logStatusMap['$medId|$dateKey|$slot'];
          if (status == 'taken') {
            takenDoses++;
          } else if (status == 'skipped') {
            skippedDoses++;
          }
        }
      }
    }

    final int missedDoses = max(0, expectedDoses - takenDoses - skippedDoses);
    final double? percent =
        expectedDoses == 0 ? null : (takenDoses / expectedDoses * 100.0);

    return AdherenceSummary(
      days: days,
      expectedDoses: expectedDoses,
      takenDoses: takenDoses,
      skippedDoses: skippedDoses,
      snoozedDoses: snoozedCount,
      missedDoses: missedDoses,
      adherencePercent: percent,
    );
  }

  /// Generates RFC-4180 properly escaped CSV for doctor/family adherence export.
  static String buildAdherenceCsv({
    required String patientName,
    required List<dynamic> medications,
    required List<dynamic> logs,
    required String rangeLabel,
  }) {
    final Map<String, Map<String, dynamic>> medsById = {};
    for (final raw in medications) {
      if (raw is! Map) continue;
      final med = NotificationService.normalizeMedication(raw);
      medsById[med['id'].toString()] = med;
    }

    final buffer = StringBuffer();
    buffer.writeln(
      'patient_name,range,medication_name,dosage,schedule_type,slot,dose_amount,scheduled_for,status,logged_at',
    );

    for (final rawLog in logs) {
      if (rawLog is! Map) continue;
      final medId = (rawLog['medication_id'] ?? '').toString();
      final med = medsById[medId];

      final row = [
        patientName,
        rangeLabel,
        (med?['name'] ?? rawLog['medication_name'] ?? medId).toString(),
        (med?['dosage'] ?? '').toString(),
        (med?['schedule_type'] ?? '').toString(),
        (rawLog['slot'] ?? '').toString(),
        (rawLog['dose_amount'] ?? '').toString(),
        (rawLog['scheduled_for'] ?? '').toString(),
        (rawLog['status'] ?? '').toString(),
        (rawLog['logged_at'] ?? '').toString(),
      ];

      buffer.writeln(row.map(_csvEscape).join(','));
    }

    return buffer.toString();
  }

  static String _csvEscape(String value) {
    final needsQuoting = value.contains(',') ||
        value.contains('"') ||
        value.contains('\n') ||
        value.contains('\r');
    if (!needsQuoting) return value;
    final escaped = value.replaceAll('"', '""');
    return '"$escaped"';
  }
}
