import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest_all.dart' as tz;
import 'package:timezone/timezone.dart' as tz;

class NotificationService {
  static final NotificationService _instance = NotificationService._internal();
  factory NotificationService() => _instance;
  NotificationService._internal();

  final FlutterLocalNotificationsPlugin flutterLocalNotificationsPlugin =
      FlutterLocalNotificationsPlugin();

  bool _initialized = false;

  Future<void> init() async {
    tz.initializeTimeZones();
    try {
      final String timeZoneName = await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(timeZoneName));
      debugPrint('Notification timezone set to: $timeZoneName');
    } catch (e) {
      debugPrint('Failed to detect local timezone, falling back to UTC: $e');
      tz.setLocalLocation(tz.UTC);
    }

    const AndroidInitializationSettings initializationSettingsAndroid =
        AndroidInitializationSettings('@mipmap/ic_launcher');
    const InitializationSettings initializationSettings =
        InitializationSettings(android: initializationSettingsAndroid);
    await flutterLocalNotificationsPlugin.initialize(initializationSettings);
    _initialized = true;

    await requestPermissions();
  }

  /// Requests Android 13+ notification permission and exact alarm permission.
  /// Handles denial gracefully without crashing.
  Future<void> requestPermissions() async {
    try {
      final androidPlugin = flutterLocalNotificationsPlugin
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>();
      if (androidPlugin == null) return;

      final bool? notifGranted =
          await androidPlugin.requestNotificationsPermission();
      debugPrint('POST_NOTIFICATIONS granted: $notifGranted');

      final bool? exactGranted =
          await androidPlugin.requestExactAlarmsPermission();
      debugPrint('SCHEDULE_EXACT_ALARM granted: $exactGranted');
    } catch (e) {
      debugPrint('Notification permission request failed: $e');
    }
  }

  Future<void> scheduleMedicationReminders(List<dynamic> medicines) async {
    if (!_initialized) {
      await init();
    } else {
      await requestPermissions();
    }

    // Clear previously scheduled alarms so deleted or expired courses do not accumulate.
    await flutterLocalNotificationsPlugin.cancelAll();

    final tz.TZDateTime now = tz.TZDateTime.now(tz.local);
    final DateTime today = DateTime(now.year, now.month, now.day);

    for (final rawMed in medicines) {
      if (rawMed is! Map) continue;
      final med = Map<String, dynamic>.from(rawMed);

      if (med['reminderEnabled'] == false) continue;

      final String name = (med['name'] ?? 'Medicine').toString().trim();
      final String dosage = (med['dosage'] ?? '').toString().trim();
      final String startDateStr = (med['start_date'] ?? '').toString();
      final int duration = _parseDurationDays(med['duration_days']);

      final DateTime startDay = _parseLocalDate(startDateStr) ?? today;

      // Skip courses whose duration has already ended.
      DateTime endDay;
      if (duration > 0) {
        endDay = startDay.add(Duration(days: duration - 1));
        if (today.isAfter(endDay)) {
          debugPrint('Skipping expired medication course: $name');
          continue;
        }
      } else {
        // Ongoing medication (duration == 0): schedule a rolling 7-day window.
        final DateTime rollingStart = today.isAfter(startDay) ? today : startDay;
        endDay = rollingStart.add(const Duration(days: 6));
      }

      final DateTime scheduleStart = today.isAfter(startDay) ? today : startDay;
      final List<_DoseSlot> slots = _extractDoseSlots(med);

      for (DateTime day = scheduleStart;
          !day.isAfter(endDay);
          day = day.add(const Duration(days: 1))) {
        for (final slot in slots) {
          final tz.TZDateTime scheduledDate = tz.TZDateTime(
            tz.local,
            day.year,
            day.month,
            day.day,
            slot.hour,
            slot.minute,
          );

          if (!scheduledDate.isAfter(now)) continue;

          final String idKey =
              '$name|$dosage|${startDay.toIso8601String()}|${day.year}-${day.month}-${day.day}|${slot.hour}:${slot.minute}';
          final int notificationId = _deterministicId(idKey);

          final String title =
              dosage.isNotEmpty ? 'Time for $name ($dosage)' : 'Time for $name';
          final String body = slot.instruction.isNotEmpty
              ? '${slot.instruction}: please take your $name${dosage.isNotEmpty ? ' $dosage' : ''}.'
              : 'Please take your $name${dosage.isNotEmpty ? ' $dosage' : ''} now.';

          try {
            await flutterLocalNotificationsPlugin.zonedSchedule(
              notificationId,
              title,
              body,
              scheduledDate,
              const NotificationDetails(
                android: AndroidNotificationDetails(
                  'med_reminders',
                  'Medication Reminders',
                  channelDescription: 'Reminders for taking your medications',
                  importance: Importance.max,
                  priority: Priority.high,
                ),
              ),
              androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
              uiLocalNotificationDateInterpretation:
                  UILocalNotificationDateInterpretation.absoluteTime,
            );
          } catch (e) {
            debugPrint(
                'Failed to schedule alarm for $name at $scheduledDate: $e');
          }
        }
      }
    }
  }

  /// Schedules a one-shot test notification [seconds] from now in the detected local timezone.
  Future<tz.TZDateTime> scheduleTestNotification({int seconds = 10}) async {
    if (!_initialized) {
      await init();
    } else {
      await requestPermissions();
    }

    final tz.TZDateTime scheduledDate =
        tz.TZDateTime.now(tz.local).add(Duration(seconds: seconds));

    await flutterLocalNotificationsPlugin.zonedSchedule(
      999999,
      'CareSense Test Reminder',
      'Local notification fired at ${scheduledDate.hour.toString().padLeft(2, '0')}:${scheduledDate.minute.toString().padLeft(2, '0')}:${scheduledDate.second.toString().padLeft(2, '0')} (${tz.local.name}).',
      scheduledDate,
      const NotificationDetails(
        android: AndroidNotificationDetails(
          'med_reminders',
          'Medication Reminders',
          channelDescription: 'Reminders for taking your medications',
          importance: Importance.max,
          priority: Priority.high,
        ),
      ),
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime,
    );

    return scheduledDate;
  }

  int _parseDurationDays(dynamic raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw is String) return int.tryParse(raw.trim()) ?? 0;
    return 0;
  }

  DateTime? _parseLocalDate(String iso) {
    if (iso.isEmpty) return null;
    final parsed = DateTime.tryParse(iso);
    if (parsed == null) return null;
    final local = parsed.toLocal();
    return DateTime(local.year, local.month, local.day);
  }

  List<_DoseSlot> _extractDoseSlots(Map<String, dynamic> med) {
    final rawSchedules = med['schedules'];
    if (rawSchedules is List && rawSchedules.isNotEmpty) {
      final List<_DoseSlot> parsed = [];
      for (final s in rawSchedules) {
        if (s is Map) {
          final int? hour = s['hour'] is int
              ? s['hour'] as int
              : int.tryParse('${s['hour']}');
          final int? minute = s['minute'] is int
              ? s['minute'] as int
              : int.tryParse('${s['minute']}');
          if (hour != null &&
              minute != null &&
              hour >= 0 &&
              hour <= 23 &&
              minute >= 0 &&
              minute <= 59) {
            parsed.add(_DoseSlot(
              hour: hour,
              minute: minute,
              instruction: (s['instruction'] ?? '').toString(),
            ));
          }
        }
      }
      if (parsed.isNotEmpty) return parsed;
    }

    // Fallback: infer slots from frequency text when schedules array is absent.
    final freq = (med['frequency'] ?? '').toString().toLowerCase();
    final List<_DoseSlot> inferred = [];
    if (freq.contains('1-1-1') ||
        freq.contains('tds') ||
        freq.contains('tid') ||
        freq.contains('three times') ||
        freq.contains('thrice')) {
      inferred.addAll(const [
        _DoseSlot(hour: 9, minute: 0, instruction: 'Morning'),
        _DoseSlot(hour: 14, minute: 0, instruction: 'Afternoon'),
        _DoseSlot(hour: 20, minute: 0, instruction: 'Night'),
      ]);
    } else if (freq.contains('1-0-1') ||
        freq.contains('bd') ||
        freq.contains('bid') ||
        freq.contains('twice') ||
        freq.contains('two times')) {
      inferred.addAll(const [
        _DoseSlot(hour: 9, minute: 0, instruction: 'Morning'),
        _DoseSlot(hour: 20, minute: 0, instruction: 'Night'),
      ]);
    } else if (freq.contains('0-0-1') ||
        freq.contains('night') ||
        freq.contains('evening') ||
        freq.contains('hs')) {
      inferred.add(const _DoseSlot(hour: 20, minute: 0, instruction: 'Night'));
    } else if (freq.contains('0-1-0') ||
        freq.contains('afternoon') ||
        freq.contains('lunch')) {
      inferred
          .add(const _DoseSlot(hour: 14, minute: 0, instruction: 'Afternoon'));
    } else {
      inferred.add(const _DoseSlot(hour: 9, minute: 0, instruction: 'Morning'));
    }
    return inferred;
  }

  /// FNV-1a 32-bit hash masked to a non-negative 31-bit integer for Android notification IDs.
  int _deterministicId(String input) {
    int hash = 0x811c9dc5;
    for (final codeUnit in input.codeUnits) {
      hash ^= codeUnit;
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    return hash & 0x7FFFFFFF;
  }
}

class _DoseSlot {
  final int hour;
  final int minute;
  final String instruction;
  const _DoseSlot({
    required this.hour,
    required this.minute,
    required this.instruction,
  });
}
