import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:frontend/services/dose_log_service.dart';
import 'package:timezone/data/latest_all.dart' as tz;
import 'package:timezone/timezone.dart' as tz;

const String actionTakenId = 'action_taken';
const String actionSkipId = 'action_skip';
const String actionSnoozeId = 'action_snooze';

const List<AndroidNotificationAction> kDoseNotificationActions = [
  AndroidNotificationAction(
    actionTakenId,
    'Taken',
    showsUserInterface: false,
    cancelNotification: true,
  ),
  AndroidNotificationAction(
    actionSkipId,
    'Skip',
    showsUserInterface: false,
    cancelNotification: true,
  ),
  AndroidNotificationAction(
    actionSnoozeId,
    'Snooze 15m',
    showsUserInterface: false,
    cancelNotification: true,
  ),
];

/// Background isolate entry point for Android notification action buttons.
@pragma('vm:entry-point')
Future<void> notificationTapBackground(NotificationResponse response) async {
  debugPrint(
    '[CareSense][BG] notificationTapBackground actionId=${response.actionId} id=${response.id}',
  );
  WidgetsFlutterBinding.ensureInitialized();
  await NotificationService.ensureTimezoneInitialized();
  await NotificationService.handleNotificationAction(response);
}

class NotificationService {
  static final NotificationService _instance = NotificationService._internal();
  factory NotificationService() => _instance;
  NotificationService._internal();

  static const List<String> validSlots = [
    'morning',
    'afternoon',
    'evening',
    'night',
  ];

  static const Map<String, String> defaultSlotTimes = {
    'morning': '08:00',
    'afternoon': '13:00',
    'evening': '18:00',
    'night': '21:00',
  };

  static bool _tzInitialized = false;

  final FlutterLocalNotificationsPlugin flutterLocalNotificationsPlugin =
      FlutterLocalNotificationsPlugin();

  bool _initialized = false;

  static Future<void> ensureTimezoneInitialized() async {
    if (_tzInitialized) return;
    tz.initializeTimeZones();
    try {
      final String timeZoneName = await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(timeZoneName));
      debugPrint('Notification timezone set to: $timeZoneName');
    } catch (e) {
      debugPrint('Failed to detect local timezone, falling back to UTC: $e');
      tz.setLocalLocation(tz.UTC);
    }
    _tzInitialized = true;
  }

  static AndroidNotificationDetails _buildDoseNotificationDetails() {
    return const AndroidNotificationDetails(
      'med_reminders',
      'Medication Reminders',
      channelDescription: 'Reminders for taking your medications',
      importance: Importance.max,
      priority: Priority.high,
      actions: kDoseNotificationActions,
    );
  }

  /// Handles `Taken`, `Skip`, and `Snooze 15m` actions in both foreground and background isolates.
  static Future<void> handleNotificationAction(NotificationResponse response) async {
    final actionId = response.actionId;
    debugPrint(
      '[CareSense][ACTION] handleNotificationAction actionId=$actionId id=${response.id} payloadLen=${response.payload?.length ?? 0}',
    );
    if (actionId == null || actionId.isEmpty) return;

    final rawPayload = response.payload;
    if (rawPayload == null || rawPayload.isEmpty) return;

    Map<String, dynamic> payload;
    try {
      final decoded = jsonDecode(rawPayload);
      if (decoded is! Map) return;
      payload = Map<String, dynamic>.from(decoded);
    } catch (e) {
      debugPrint('Invalid notification payload: $e');
      return;
    }

    final String medicationId = (payload['medication_id'] ?? '').toString();
    final String medicationName = (payload['medication_name'] ?? 'Medicine').toString();
    final String? dosage = payload['dosage']?.toString();
    final String slot = (payload['slot'] ?? 'morning').toString();
    final String doseAmount = (payload['dose_amount'] ?? '1').toString();
    final String mealTiming = (payload['meal_timing'] ?? 'any').toString();
    final String? scheduledForStr = payload['scheduled_for']?.toString();
    final DateTime? scheduledFor =
        scheduledForStr != null ? DateTime.tryParse(scheduledForStr) : null;

    if (medicationId.isEmpty) return;

    if (actionId == actionTakenId || actionId == actionSkipId) {
      final status = actionId == actionTakenId ? 'taken' : 'skipped';
      await DoseLogService.recordDoseLog(
        medicationId: medicationId,
        slot: validSlots.contains(slot) || slot == 'as_needed' ? slot : 'morning',
        doseAmount: doseAmount,
        status: status,
        scheduledFor: scheduledFor,
      );
      debugPrint('Logged dose action=$status for $medicationName ($slot)');
    } else if (actionId == actionSnoozeId) {
      await DoseLogService.recordDoseLog(
        medicationId: medicationId,
        slot: validSlots.contains(slot) || slot == 'as_needed' ? slot : 'morning',
        doseAmount: doseAmount,
        status: 'snoozed',
        scheduledFor: scheduledFor,
      );

      await ensureTimezoneInitialized();
      final plugin = FlutterLocalNotificationsPlugin();
      const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
      await plugin.initialize(
        const InitializationSettings(android: androidInit),
        onDidReceiveBackgroundNotificationResponse: notificationTapBackground,
      );

      final tz.TZDateTime snoozeTime =
          tz.TZDateTime.now(tz.local).add(const Duration(minutes: 15));
      final String displayDosage =
          (dosage != null && dosage.isNotEmpty) ? ' ($dosage)' : '';
      final String mealLabel = formatMealTiming(mealTiming);
      final String mealSuffix = mealLabel.isNotEmpty ? ' — $mealLabel' : '';
      final int snoozeId =
          deterministicId('snooze|$medicationId|$slot|${snoozeTime.millisecondsSinceEpoch}');

      await plugin.zonedSchedule(
        snoozeId,
        'Snoozed: $medicationName$displayDosage',
        'Take $doseAmount dose of $medicationName$displayDosage$mealSuffix',
        snoozeTime,
        NotificationDetails(android: _buildDoseNotificationDetails()),
        payload: jsonEncode(payload),
        androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
      );
      debugPrint('Snoozed $medicationName ($slot) until $snoozeTime');
    }
  }

  /// Normalizes both the locked v2 medication schema (`slot_doses`, `schedule_type`)
  /// and legacy `saved_medications` entries (`schedules` list) so older records
  /// migrate cleanly without crashing.
  static Map<String, dynamic> normalizeMedication(Map raw) {
    final map = Map<String, dynamic>.from(raw);
    final String rawScheduleType = (map['schedule_type'] ?? '').toString();
    final bool hasNewSchema = rawScheduleType.isNotEmpty ||
        map.containsKey('slot_doses') ||
        map.containsKey('slot_times');

    final Map<String, String> slotTimes = Map<String, String>.from(defaultSlotTimes);
    if (map['slot_times'] is Map) {
      (map['slot_times'] as Map).forEach((k, v) {
        final key = k.toString();
        final val = v?.toString() ?? '';
        if (validSlots.contains(key) && val.contains(':')) {
          slotTimes[key] = val;
        }
      });
    }

    String scheduleType;
    final Map<String, String> slotDoses = {};

    if (hasNewSchema) {
      scheduleType = rawScheduleType.isNotEmpty ? rawScheduleType : 'needs_review';
      if (scheduleType == 'daily' && map['slot_doses'] is Map) {
        (map['slot_doses'] as Map).forEach((k, v) {
          final key = k.toString();
          final val = v?.toString().trim() ?? '';
          if (validSlots.contains(key) && val.isNotEmpty && val != '0' && val != '0.0') {
            slotDoses[key] = val;
          }
        });
      }
      if (scheduleType == 'daily' && slotDoses.isEmpty) {
        scheduleType = 'needs_review';
      }
    } else {
      final String freqText =
          (map['frequency_raw'] ?? map['frequency'] ?? '').toString().toLowerCase();
      if (freqText.contains('sos') ||
          freqText.contains('prn') ||
          freqText.contains('as needed')) {
        scheduleType = 'as_needed';
      } else if (map['schedules'] is List && (map['schedules'] as List).isNotEmpty) {
        for (final s in map['schedules'] as List) {
          if (s is Map) {
            final int? hour = s['hour'] is int
                ? s['hour'] as int
                : int.tryParse('${s['hour']}');
            final int? minute = s['minute'] is int
                ? s['minute'] as int
                : int.tryParse('${s['minute']}');
            if (hour == null) continue;
            final String slot;
            if (hour < 12) {
              slot = 'morning';
            } else if (hour < 17) {
              slot = 'afternoon';
            } else if (hour < 20) {
              slot = 'evening';
            } else {
              slot = 'night';
            }
            slotDoses[slot] = '1';
            final mm = (minute ?? 0).toString().padLeft(2, '0');
            final hh = hour.toString().padLeft(2, '0');
            slotTimes[slot] = '$hh:$mm';
          }
        }
        scheduleType = slotDoses.isNotEmpty ? 'daily' : 'needs_review';
      } else {
        scheduleType = 'needs_review';
      }
    }

    String mealTiming = (map['meal_timing'] ?? '').toString();
    if (!const {'before_meal', 'after_meal', 'with_meal', 'any'}.contains(mealTiming)) {
      final legacyFreq = (map['frequency'] ?? '').toString().toLowerCase();
      if (legacyFreq.contains('before')) {
        mealTiming = 'before_meal';
      } else if (legacyFreq.contains('after')) {
        mealTiming = 'after_meal';
      } else if (legacyFreq.contains('with meal') || legacyFreq.contains('with food')) {
        mealTiming = 'with_meal';
      } else {
        mealTiming = 'any';
      }
    }

    final int? durationDays = parseNullableDurationDays(map['duration_days']);
    final List<String> unclearFields = [];
    if (map['unclear_fields'] is List) {
      for (final f in map['unclear_fields'] as List) {
        unclearFields.add(f.toString());
      }
    }

    return {
      ...map,
      'id': (map['id'] ?? '').toString().isNotEmpty
          ? map['id'].toString()
          : '${map['name'] ?? 'med'}-${map['start_date'] ?? 'legacy'}',
      'name': (map['name'] ?? 'Medicine').toString().trim(),
      'dosage': map['dosage']?.toString().trim().isNotEmpty == true
          ? map['dosage'].toString().trim()
          : null,
      'frequency_raw': map['frequency_raw']?.toString() ?? map['frequency']?.toString(),
      'schedule_type': scheduleType,
      'slot_doses': scheduleType == 'daily' ? slotDoses : <String, String>{},
      'slot_times': slotTimes,
      'meal_timing': mealTiming,
      'duration_days': scheduleType == 'as_needed' ? null : durationDays,
      'unclear_fields': unclearFields,
      'warning_note': map['warning_note']?.toString(),
    };
  }

  static int? parseNullableDurationDays(dynamic raw) {
    if (raw == null) return null;
    if (raw is int) return raw > 0 ? raw : null;
    if (raw is num) {
      final v = raw.toInt();
      return v > 0 ? v : null;
    }
    if (raw is String) {
      final v = int.tryParse(raw.trim());
      return (v != null && v > 0) ? v : null;
    }
    return null;
  }

  static String formatMealTiming(String mealTiming) {
    switch (mealTiming) {
      case 'before_meal':
        return 'Before meal';
      case 'after_meal':
        return 'After meal';
      case 'with_meal':
        return 'With meal';
      default:
        return '';
    }
  }

  static String formatSlotLabel(String slot) {
    switch (slot) {
      case 'morning':
        return 'Morning';
      case 'afternoon':
        return 'Afternoon';
      case 'evening':
        return 'Evening';
      case 'night':
        return 'Night';
      default:
        return slot;
    }
  }

  Future<void> init() async {
    await ensureTimezoneInitialized();

    const AndroidInitializationSettings initializationSettingsAndroid =
        AndroidInitializationSettings('@mipmap/ic_launcher');
    const InitializationSettings initializationSettings =
        InitializationSettings(android: initializationSettingsAndroid);
    await flutterLocalNotificationsPlugin.initialize(
      initializationSettings,
      onDidReceiveNotificationResponse: handleNotificationAction,
      onDidReceiveBackgroundNotificationResponse: notificationTapBackground,
    );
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

  /// Deterministic notification IDs for a medication across a date window.
  static int deterministicId(String input) {
    int hash = 0x811c9dc5;
    for (final codeUnit in input.codeUnits) {
      hash ^= codeUnit;
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    return hash & 0x7FFFFFFF;
  }

  Future<void> cancelMedicationAlarms(Map rawMed) async {
    final med = normalizeMedication(rawMed);
    final String medId = med['id'].toString();
    final tz.TZDateTime now = tz.TZDateTime.now(tz.local);
    final DateTime today = DateTime(now.year, now.month, now.day);
    final DateTime startDay =
        _parseLocalDate((med['start_date'] ?? '').toString()) ?? today;
    final int days = med['duration_days'] is int ? med['duration_days'] as int : 7;
    final int window = days > 0 ? days : 7;

    for (int i = 0; i < window; i++) {
      final day = startDay.add(Duration(days: i));
      for (final slot in validSlots) {
        final key = '$medId|${day.year}-${day.month}-${day.day}|$slot';
        try {
          await flutterLocalNotificationsPlugin.cancel(deterministicId(key));
        } catch (_) {}
      }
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
      final med = normalizeMedication(rawMed);

      if (med['reminderEnabled'] == false) continue;

      final String scheduleType = med['schedule_type'] as String;
      final Map<String, String> slotDoses =
          Map<String, String>.from(med['slot_doses'] as Map);

      // Hard safety guard: NEVER schedule automatic alarms for non-daily or empty schedules.
      if (scheduleType != 'daily' || slotDoses.isEmpty) {
        await cancelMedicationAlarms(med);
        debugPrint(
          'Skipping alarms for ${med['name']} (schedule_type=$scheduleType, slots=${slotDoses.length}).',
        );
        continue;
      }

      final String medId = med['id'].toString();
      final String name = (med['name'] ?? 'Medicine').toString().trim();
      final String? dosage = med['dosage'] as String?;
      final int? duration = med['duration_days'] as int?;
      final String mealTiming = (med['meal_timing'] ?? 'any').toString();
      final String mealLabel = formatMealTiming(mealTiming);
      final Map<String, String> slotTimes =
          Map<String, String>.from(med['slot_times'] as Map);

      final DateTime startDay =
          _parseLocalDate((med['start_date'] ?? '').toString()) ?? today;

      final DateTime endDay;
      if (duration != null && duration > 0) {
        endDay = startDay.add(Duration(days: duration - 1));
        if (today.isAfter(endDay)) {
          await cancelMedicationAlarms(med);
          debugPrint('Skipping expired medication course: $name');
          continue;
        }
      } else {
        final DateTime rollingStart = today.isAfter(startDay) ? today : startDay;
        endDay = rollingStart.add(const Duration(days: 6));
      }

      final DateTime scheduleStart = today.isAfter(startDay) ? today : startDay;

      for (DateTime day = scheduleStart;
          !day.isAfter(endDay);
          day = day.add(const Duration(days: 1))) {
        for (final slot in validSlots) {
          final String? doseAmount = slotDoses[slot];
          if (doseAmount == null || doseAmount.isEmpty) continue;

          final String timeStr = slotTimes[slot] ?? defaultSlotTimes[slot]!;
          final parts = timeStr.split(':');
          final int hour = int.tryParse(parts[0]) ?? 8;
          final int minute = parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0;

          final tz.TZDateTime scheduledDate = tz.TZDateTime(
            tz.local,
            day.year,
            day.month,
            day.day,
            hour,
            minute,
          );

          if (!scheduledDate.isAfter(now)) continue;

          final String idKey = '$medId|${day.year}-${day.month}-${day.day}|$slot';
          final int notificationId = deterministicId(idKey);

          final String displayDosage =
              (dosage != null && dosage.isNotEmpty) ? ' ($dosage)' : '';
          final String title = 'Time for $name$displayDosage';
          final String mealSuffix = mealLabel.isNotEmpty ? ' — $mealLabel' : '';
          final String body =
              'Take $doseAmount dose of $name$displayDosage$mealSuffix';

          final payload = jsonEncode({
            'medication_id': medId,
            'medication_name': name,
            'dosage': dosage,
            'slot': slot,
            'dose_amount': doseAmount,
            'meal_timing': mealTiming,
            'scheduled_for': DoseLogService.formatIsoWithOffset(scheduledDate),
          });

          try {
            await flutterLocalNotificationsPlugin.zonedSchedule(
              notificationId,
              title,
              body,
              scheduledDate,
              NotificationDetails(android: _buildDoseNotificationDetails()),
              payload: payload,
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

  /// Schedules a sample medication notification [seconds] from now WITH
  /// Taken / Skip / Snooze 15m actions for instant on-device verification.
  Future<tz.TZDateTime> scheduleQuickTestWithActions({int seconds = 10}) async {
    if (!_initialized) {
      await init();
    } else {
      await requestPermissions();
    }

    final tz.TZDateTime scheduledDate =
        tz.TZDateTime.now(tz.local).add(Duration(seconds: seconds));

    final payload = jsonEncode({
      'medication_id': 'test-reminder-demo',
      'medication_name': 'CareSense Demo Med',
      'dosage': '500 mg',
      'slot': 'morning',
      'dose_amount': '1',
      'meal_timing': 'after_meal',
      'scheduled_for': DoseLogService.formatIsoWithOffset(scheduledDate),
    });

    await flutterLocalNotificationsPlugin.zonedSchedule(
      999999,
      'CareSense Test Reminder (500 mg)',
      'Take 1 dose of CareSense Demo Med (500 mg) — After meal',
      scheduledDate,
      NotificationDetails(android: _buildDoseNotificationDetails()),
      payload: payload,
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime,
    );

    return scheduledDate;
  }

  Future<tz.TZDateTime> scheduleTestNotification({int seconds = 10}) =>
      scheduleQuickTestWithActions(seconds: seconds);

  DateTime? _parseLocalDate(String iso) {
    if (iso.isEmpty) return null;
    final parsed = DateTime.tryParse(iso);
    if (parsed == null) return null;
    final local = parsed.toLocal();
    return DateTime(local.year, local.month, local.day);
  }
}
