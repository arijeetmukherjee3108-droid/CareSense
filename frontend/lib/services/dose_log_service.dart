import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart' show TimeOfDay, ValueNotifier, debugPrint;
import 'package:frontend/core/user_storage.dart';
import 'package:frontend/services/notification_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Formats a numeric dose quantity with a clean human unit inferred from [dosageText]
/// (e.g., `1` -> `'1 tablet'`, `1.5` -> `'1.5 tablets'`, `5` + `'5 ml syrup'` -> `'5 ml'`).
String formatDoseQuantity(num qty, {String? dosageText}) {
  final String numStr = qty == qty.roundToDouble()
      ? qty.toInt().toString()
      : qty.toString().replaceAll(RegExp(r'\.?0+$'), '');
  final bool isSingular = qty == 1;
  final String lower = (dosageText ?? '').toLowerCase();

  final String unit;
  if (lower.contains('capsule') || RegExp(r'\bcap(s)?\b').hasMatch(lower)) {
    unit = isSingular ? 'capsule' : 'capsules';
  } else if (lower.contains('ml') || lower.contains('syrup')) {
    unit = 'ml';
  } else if (lower.contains('drop')) {
    unit = isSingular ? 'drop' : 'drops';
  } else if (lower.contains('sachet')) {
    unit = isSingular ? 'sachet' : 'sachets';
  } else if (lower.contains('puff') || lower.contains('spray')) {
    unit = isSingular ? 'puff' : 'puffs';
  } else {
    unit = isSingular ? 'tablet' : 'tablets';
  }
  return '$numStr $unit';
}

/// Allowed local clock window for a named daily medication slot.
class DoseSlotRange {
  final String key;
  final String label;
  final int minHour;
  final int maxHour; // inclusive (minutes 0..59)
  final String rangeLabel;
  final String defaultTime24;

  const DoseSlotRange({
    required this.key,
    required this.label,
    required this.minHour,
    required this.maxHour,
    required this.rangeLabel,
    required this.defaultTime24,
  });
}

const Map<String, DoseSlotRange> kDoseSlotRanges = {
  'morning': DoseSlotRange(
    key: 'morning',
    label: 'Morning',
    minHour: 5,
    maxHour: 11,
    rangeLabel: '5:00 AM – 11:59 AM',
    defaultTime24: '08:00',
  ),
  'afternoon': DoseSlotRange(
    key: 'afternoon',
    label: 'Afternoon',
    minHour: 12,
    maxHour: 16,
    rangeLabel: '12:00 PM – 4:59 PM',
    defaultTime24: '13:30',
  ),
  'evening': DoseSlotRange(
    key: 'evening',
    label: 'Evening',
    minHour: 17,
    maxHour: 19,
    rangeLabel: '5:00 PM – 7:59 PM',
    defaultTime24: '18:00',
  ),
  'night': DoseSlotRange(
    key: 'night',
    label: 'Night',
    minHour: 20,
    maxHour: 23,
    rangeLabel: '8:00 PM – 11:59 PM',
    defaultTime24: '21:00',
  ),
};

/// Returns `true` when [time] falls strictly within [slotKey]'s allowed window.
bool isTimeValidForSlot(String slotKey, TimeOfDay time) {
  final range = kDoseSlotRanges[slotKey];
  if (range == null) return true;
  return time.hour >= range.minHour && time.hour <= range.maxHour;
}

/// Clamps [time] into [slotKey]'s allowed window so out-of-range times are never persisted.
TimeOfDay clampTimeToSlot(String slotKey, TimeOfDay time) {
  final range = kDoseSlotRanges[slotKey];
  if (range == null) return time;
  if (time.hour < range.minHour) {
    return TimeOfDay(hour: range.minHour, minute: 0);
  }
  if (time.hour > range.maxHour) {
    return TimeOfDay(hour: range.maxHour, minute: 59);
  }
  return time;
}

/// Time-slot action window for an untouched scheduled daily dose.
enum DoseActionWindow { upcoming, active, missed, locked }

/// Returns `true` when [date]'s local calendar date is strictly more than
/// 3 calendar days before [now]'s local calendar date.
bool isCalendarDateLocked(DateTime date, {DateTime? now}) {
  final ref = (now ?? DateTime.now()).toLocal();
  final localDate = date.toLocal();
  final todayDate = DateTime(ref.year, ref.month, ref.day);
  final targetDate = DateTime(localDate.year, localDate.month, localDate.day);
  return todayDate.difference(targetDate).inDays > 3;
}

/// Returns whether an untouched scheduled dose is:
/// - [DoseActionWindow.locked]: strictly more than 3 calendar days old (SOS exempt)
/// - [DoseActionWindow.missed]: previous local calendar day (up to 3 days) or > 2 hours overdue today
/// - [DoseActionWindow.upcoming]: more than [earlyWindow] before `scheduledFor` (or future day)
/// - [DoseActionWindow.active]: from `scheduledFor - earlyWindow` through `scheduledFor + 2h`
DoseActionWindow getDoseActionWindow(
  DateTime scheduledFor, {
  DateTime? now,
  Duration earlyWindow = const Duration(minutes: 30),
  bool isAsNeeded = false,
}) {
  final ref = (now ?? DateTime.now()).toLocal();
  final localSched = scheduledFor.toLocal();
  if (!isAsNeeded && isCalendarDateLocked(localSched, now: ref)) {
    return DoseActionWindow.locked;
  }
  if (isDoseMissed(localSched, now: ref)) {
    return DoseActionWindow.missed;
  }
  if (ref.isBefore(localSched.subtract(earlyWindow))) {
    return DoseActionWindow.upcoming;
  }
  return DoseActionWindow.active;
}

/// Returns `true` when an untouched `'snoozed'` dose is still within its
/// active snooze window: `now <= max(scheduledFor + 2 hours, snoozedUntil + 30 minutes)`.
/// If `snoozedUntil` is null, falls back to `scheduledFor + 2 hours`.
bool isSnoozedUntilActive(
  DateTime scheduledFor,
  DateTime? snoozedUntil,
  DateTime now,
) {
  final ref = now.toLocal();
  final localSched = scheduledFor.toLocal();
  final DateTime baseExpiry = localSched.add(const Duration(hours: 2));
  final DateTime cutoff;
  if (snoozedUntil != null) {
    final snoozeExpiry = snoozedUntil.toLocal().add(const Duration(minutes: 30));
    cutoff = snoozeExpiry.isAfter(baseExpiry) ? snoozeExpiry : baseExpiry;
  } else {
    cutoff = baseExpiry;
  }
  return !ref.isAfter(cutoff);
}

/// Returns `true` when [log] represents an active (non-expired) `'snoozed'` dose.
/// Once past `max(scheduledFor + 2h, snoozedUntil + 30m)`, returns `false` so
/// callers automatically fall back to treating the dose as `Missed`.
bool isSnoozeActive(
  Map<String, dynamic>? log,
  DateTime scheduledFor,
  DateTime now,
) {
  if (log == null || log['status']?.toString() != 'snoozed') return false;
  final rawSnooze = log['snoozed_until']?.toString();
  final parsedSnooze =
      rawSnooze != null ? DateTime.tryParse(rawSnooze)?.toLocal() : null;
  return isSnoozedUntilActive(scheduledFor, parsedSnooze, now);
}

/// Returns `true` when an untouched scheduled dose should be treated as missed:
/// any previous local calendar day, or more than 2 hours past its scheduled time today.
bool isDoseMissed(DateTime scheduledFor, {DateTime? now}) {
  final ref = (now ?? DateTime.now()).toLocal();
  final localSched = scheduledFor.toLocal();
  final today = DateTime(ref.year, ref.month, ref.day);
  final schedDay = DateTime(localSched.year, localSched.month, localSched.day);
  if (schedDay.isBefore(today)) return true;
  if (schedDay.isAfter(today)) return false;
  return ref.isAfter(localSched.add(const Duration(hours: 2)));
}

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
  static String get storageKey => UserStorage.key('dose_logs');

  /// Broadcasts every local dose log write so Home, Meds, and dock badge stay in sync.
  static final ValueNotifier<int> changesTick = ValueNotifier<int>(0);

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
    return UserStorage.currentUidOrNull;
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
  /// When [isRetroactive] is `true`, `taken_at` is stored as `null` and
  /// `is_retroactive` is flagged so UI and CSV exports omit misleading clock times.
  static Future<Map<String, dynamic>> recordDoseLog({
    required String medicationId,
    required String slot,
    required String doseAmount,
    required String status,
    DateTime? scheduledFor,
    DateTime? loggedAt,
    DateTime? snoozedUntil,
    String? userId,
    bool isRetroactive = false,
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
    final String? takenAtIso =
        status == 'taken' && !isRetroactive ? loggedAtIso : null;
    final String? snoozedUntilIso =
        status == 'snoozed' && snoozedUntil != null ? formatIsoWithOffset(snoozedUntil) : null;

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
        'taken_at': takenAtIso,
        if (isRetroactive) 'is_retroactive': true,
        'snoozed_until': ?snoozedUntilIso,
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
        'taken_at': takenAtIso,
        if (isRetroactive) 'is_retroactive': true,
        'snoozed_until': ?snoozedUntilIso,
        'synced': synced,
      };
      logs.add(entry);
    }

    await prefs.setString(storageKey, jsonEncode(logs));
    changesTick.value++;
    return entry;
  }

  /// Removes a single scheduled dose log entry for [medicationId] + [slot] on
  /// [scheduledFor]'s local calendar day (used by Undo actions).
  static Future<void> removeDoseLog({
    required String medicationId,
    required String slot,
    required DateTime scheduledFor,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    try {
      await prefs.reload();
    } catch (e) {
      debugPrint('SharedPreferences reload skipped: $e');
    }

    final raw = prefs.getString(storageKey) ?? '[]';
    final dynamic decoded = jsonDecode(raw);
    if (decoded is! List) return;

    final targetDate = localDateKey(scheduledFor);
    final List<Map<String, dynamic>> kept = [];
    final List<String> removedIds = [];
    bool changed = false;

    for (final item in decoded) {
      if (item is! Map) continue;
      final map = Map<String, dynamic>.from(item);
      final matchesMed = map['medication_id']?.toString() == medicationId;
      final matchesSlot = map['slot']?.toString() == slot;
      final ts = DateTime.tryParse(
        (map['scheduled_for'] ?? map['logged_at'] ?? '').toString(),
      );
      if (matchesMed &&
          matchesSlot &&
          ts != null &&
          localDateKey(ts) == targetDate) {
        final id = map['id']?.toString() ?? '';
        if (id.isNotEmpty) {
          removedIds.add(id);
        }
        changed = true;
        continue;
      }
      kept.add(map);
    }

    if (changed) {
      await prefs.setString(storageKey, jsonEncode(kept));
      if (removedIds.isNotEmpty) {
        final pendingKey = UserStorage.key('pending_deleted_dose_log_ids');
        final existingRaw = prefs.getString(pendingKey) ?? '[]';
        final Set<String> pending = {};
        try {
          final parsed = jsonDecode(existingRaw);
          if (parsed is List) {
            for (final id in parsed) {
              pending.add(id.toString());
            }
          }
        } catch (_) {}
        pending.addAll(removedIds);
        await prefs.setString(pendingKey, jsonEncode(pending.toList()));
      }
      changesTick.value++;
    }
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
    int missedDoses = 0;

    for (final rawMed in medications) {
      if (rawMed is! Map) continue;
      final med = NotificationService.normalizeMedication(rawMed);
      if (med['schedule_type'] != 'daily') continue;

      final slotDoses = med['slot_doses'];
      if (slotDoses is! Map || slotDoses.isEmpty) continue;

      final slotTimes = med['slot_times'] is Map
          ? Map<String, String>.from(
              (med['slot_times'] as Map).map((k, v) => MapEntry('$k', '$v')),
            )
          : NotificationService.defaultSlotTimes;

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
          final status = logStatusMap['$medId|$dateKey|$slot'];
          if (status == 'taken') {
            expectedDoses++;
            takenDoses++;
          } else if (status == 'skipped') {
            expectedDoses++;
            skippedDoses++;
          } else {
            final timeStr = slotTimes[slot.toString()] ??
                NotificationService.defaultSlotTimes[slot.toString()] ??
                '08:00';
            final parts = timeStr.split(':');
            final hour = int.tryParse(parts[0]) ?? 8;
            final minute = parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0;
            final scheduledFor =
                DateTime(day.year, day.month, day.day, hour, minute);
            if (isDoseMissed(scheduledFor, now: refLocal)) {
              expectedDoses++;
              missedDoses++;
            }
          }
        }
      }
    }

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

      final String status = (rawLog['status'] ?? '').toString();
      final bool isRetroactive = rawLog['is_retroactive'] == true ||
          (status == 'taken' &&
              rawLog.containsKey('taken_at') &&
              rawLog['taken_at'] == null);
      final String exportedTime = isRetroactive
          ? 'Retroactive'
          : (rawLog['taken_at'] ?? rawLog['logged_at'] ?? '').toString();

      final row = [
        patientName,
        rangeLabel,
        (med?['name'] ?? rawLog['medication_name'] ?? medId).toString(),
        (med?['dosage'] ?? '').toString(),
        (med?['schedule_type'] ?? '').toString(),
        (rawLog['slot'] ?? '').toString(),
        (rawLog['dose_amount'] ?? '').toString(),
        (rawLog['scheduled_for'] ?? '').toString(),
        status,
        exportedTime,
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
