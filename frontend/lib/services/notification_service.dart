import 'dart:convert';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:frontend/core/user_storage.dart';
import 'package:frontend/services/dose_log_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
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

  static const MethodChannel _settingsChannel =
      MethodChannel('com.caresense.app/notifications');

  /// Emits `true` when OS notifications are denied/disabled or scheduling
  /// genuinely fails even after `inexactAllowWhileIdle` fallback.
  static final ValueNotifier<bool> permissionWarningNotifier =
      ValueNotifier<bool>(false);

  static bool _userDismissedWarning = false;

  static void dismissPermissionWarning() {
    _userDismissedWarning = true;
    permissionWarningNotifier.value = false;
  }

  static bool _tzInitialized = false;

  final FlutterLocalNotificationsPlugin flutterLocalNotificationsPlugin =
      FlutterLocalNotificationsPlugin();

  bool _initialized = false;

  static const AndroidNotificationChannel _doseChannel =
      AndroidNotificationChannel(
    'med_reminders',
    'Medication Reminders',
    description: 'Reminders for taking your medications',
    importance: Importance.max,
  );

  static tz.Location _locationMatchingOffset(Duration targetOffset) {
    for (final location in tz.timeZoneDatabase.locations.values) {
      final current = tz.TZDateTime.now(location);
      if (current.timeZoneOffset == targetOffset) {
        return location;
      }
    }
    return tz.UTC;
  }

  static Future<void> ensureTimezoneInitialized() async {
    if (_tzInitialized) return;
    tz.initializeTimeZones();
    try {
      final String timeZoneName = await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(timeZoneName));
      if (kDebugMode) {
        debugPrint('[CareSense][TZ] Local timezone set to: $timeZoneName');
      }
    } catch (e) {
      final offset = DateTime.now().timeZoneOffset;
      final fallback = _locationMatchingOffset(offset);
      tz.setLocalLocation(fallback);
      if (kDebugMode) {
        debugPrint(
          '[CareSense][TZ] getLocalTimezone failed ($e); resolved offset $offset to ${fallback.name}',
        );
      }
    }
    _tzInitialized = true;
  }

  static Future<void> _ensureAndroidChannel(
    FlutterLocalNotificationsPlugin plugin,
  ) async {
    try {
      final androidPlugin = plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      await androidPlugin?.createNotificationChannel(_doseChannel);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[CareSense][CH] Failed to create notification channel: $e');
      }
    }
  }

  static Future<void> _debugLogPendingNotifications(
    FlutterLocalNotificationsPlugin plugin,
    String contextLabel,
  ) async {
    if (!kDebugMode) return;
    try {
      final pending = await plugin.pendingNotificationRequests();
      final summary = pending
          .map((p) => 'id=${p.id}("${p.title ?? ""}")')
          .join(', ');
      debugPrint(
        '[CareSense][PENDING][$contextLabel] count=${pending.length} [$summary]',
      );
    } catch (e) {
      debugPrint('[CareSense][PENDING][$contextLabel] check failed: $e');
    }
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

    await ensureTimezoneInitialized();
    final DateTime targetDay = (scheduledFor ?? tz.TZDateTime.now(tz.local)).toLocal();
    final String normalizedSlot =
        validSlots.contains(slot) || slot == 'as_needed' ? slot : 'morning';

    if (actionId == actionTakenId || actionId == actionSkipId) {
      final status = actionId == actionTakenId ? 'taken' : 'skipped';
      await DoseLogService.recordDoseLog(
        medicationId: medicationId,
        slot: normalizedSlot,
        doseAmount: doseAmount,
        status: status,
        scheduledFor: scheduledFor,
      );
      await cancelSlotNotifications(
        medicationId: medicationId,
        day: targetDay,
        slot: normalizedSlot,
      );
      debugPrint('Logged dose action=$status for $medicationName ($normalizedSlot)');
    } else if (actionId == actionSnoozeId) {
      final tz.TZDateTime snoozeTime =
          tz.TZDateTime.now(tz.local).add(const Duration(minutes: 15));

      await DoseLogService.recordDoseLog(
        medicationId: medicationId,
        slot: normalizedSlot,
        doseAmount: doseAmount,
        status: 'snoozed',
        scheduledFor: scheduledFor,
        snoozedUntil: snoozeTime,
      );

      final plugin = FlutterLocalNotificationsPlugin();
      const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
      // Omit onDidReceiveBackgroundNotificationResponse here so a headless
      // background isolate never re-registers the dispatcher handle.
      await plugin.initialize(
        const InitializationSettings(android: androidInit),
        onDidReceiveNotificationResponse: handleNotificationAction,
      );
      await _ensureAndroidChannel(plugin);

      final String displayDosage =
          (dosage != null && dosage.isNotEmpty) ? ' ($dosage)' : '';
      final String mealLabel = formatMealTiming(mealTiming);
      final String mealSuffix = mealLabel.isNotEmpty ? ' — $mealLabel' : '';
      final int snoozeId =
          snoozeNotificationId(medicationId, targetDay, normalizedSlot);

      try {
        await plugin.cancel(snoozeId);
      } catch (_) {}

      await _zonedScheduleWithFallback(
        plugin: plugin,
        id: snoozeId,
        title: 'Snoozed: $medicationName$displayDosage',
        body: 'Take $doseAmount dose of $medicationName$displayDosage$mealSuffix',
        scheduledDate: snoozeTime,
        details: NotificationDetails(android: _buildDoseNotificationDetails()),
        payload: jsonEncode({
          ...payload,
          'scheduled_for': DoseLogService.formatIsoWithOffset(targetDay),
        }),
      );
      if (kDebugMode) {
        debugPrint(
          '[CareSense][SNOOZE] Scheduled $medicationName ($normalizedSlot) '
          'for $snoozeTime (tz=${tz.local.name}, id=$snoozeId)',
        );
      }
      await _debugLogPendingNotifications(plugin, 'after_snooze');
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
    await _ensureAndroidChannel(flutterLocalNotificationsPlugin);
    _initialized = true;

    await requestPermissions();
  }

  /// Returns whether OS-level notifications are enabled for the app.
  /// Returns `true` on non-Android platforms or when unavailable in tests.
  Future<bool> areOsNotificationsEnabled() async {
    try {
      final androidPlugin = flutterLocalNotificationsPlugin
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>();
      if (androidPlugin == null) return true;
      final bool? enabled = await androidPlugin.areNotificationsEnabled();
      return enabled ?? true;
    } catch (_) {
      return true;
    }
  }

  /// Returns whether exact alarms (`SCHEDULE_EXACT_ALARM`) are allowed by OS.
  Future<bool> canScheduleExact() async {
    try {
      final androidPlugin = flutterLocalNotificationsPlugin
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>();
      if (androidPlugin == null) return false;
      final bool? allowed = await androidPlugin.canScheduleExactNotifications();
      return allowed ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Opens Android's app notification settings screen directly.
  Future<bool> openNotificationSettings() async {
    try {
      final opened = await _settingsChannel
          .invokeMethod<bool>('openNotificationSettings');
      return opened ?? false;
    } catch (e) {
      debugPrint('Failed to open notification settings: $e');
      return false;
    }
  }

  /// Requests Android 13+ notification permission first; if still denied or
  /// permanently denied, opens Android's app notification settings screen.
  Future<bool> requestOrOpenNotificationSettings() async {
    _userDismissedWarning = false;
    try {
      final androidPlugin = flutterLocalNotificationsPlugin
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>();
      if (androidPlugin == null) {
        permissionWarningNotifier.value = false;
        return true;
      }

      bool? enabled = await androidPlugin.areNotificationsEnabled();
      if (enabled == true) {
        permissionWarningNotifier.value = false;
        return true;
      }

      final bool? granted =
          await androidPlugin.requestNotificationsPermission();
      enabled = granted ?? await androidPlugin.areNotificationsEnabled();
      if (enabled == true) {
        permissionWarningNotifier.value = false;
        return true;
      }

      // Still denied / permanently denied: launch OS app notification settings.
      await openNotificationSettings();
      return false;
    } catch (e) {
      debugPrint('requestOrOpenNotificationSettings failed: $e');
      await openNotificationSettings();
      return false;
    }
  }

  /// Requests Android 13+ notification permission and checks exact alarm status.
  /// Handles denial gracefully without crashing.
  Future<bool> requestPermissions({bool requestExact = false}) async {
    try {
      final androidPlugin = flutterLocalNotificationsPlugin
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>();
      if (androidPlugin == null) return true;

      bool? notifEnabled = await androidPlugin.areNotificationsEnabled();
      if (notifEnabled != true) {
        notifEnabled = await androidPlugin.requestNotificationsPermission();
        notifEnabled ??= await androidPlugin.areNotificationsEnabled();
      }
      debugPrint('POST_NOTIFICATIONS enabled: $notifEnabled');

      if (requestExact) {
        final bool? exactGranted =
            await androidPlugin.requestExactAlarmsPermission();
        debugPrint('SCHEDULE_EXACT_ALARM granted: $exactGranted');
      }
      return notifEnabled ?? true;
    } catch (e) {
      debugPrint('Notification permission request failed: $e');
      return true;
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

  static String _slotDatePart(DateTime day) =>
      '${day.year}-${day.month}-${day.day}';

  /// Deterministic main reminder ID for a `(medicationId, date, slot)` tuple.
  static int slotReminderId(String medicationId, DateTime day, String slot) {
    final local = day.toLocal();
    return deterministicId('$medicationId|${_slotDatePart(local)}|$slot');
  }

  /// Deterministic snooze reminder ID for a `(medicationId, date, slot)` tuple.
  static int snoozeNotificationId(
    String medicationId,
    DateTime day,
    String slot,
  ) {
    final local = day.toLocal();
    return deterministicId('snooze|$medicationId|${_slotDatePart(local)}|$slot');
  }

  /// Cancels both the scheduled reminder and any pending snooze notification
  /// for the specified `(medicationId, day, slot)`. Safe to call in tests or
  /// when no notification is currently scheduled.
  static Future<void> cancelSlotNotifications({
    required String medicationId,
    required DateTime day,
    required String slot,
    FlutterLocalNotificationsPlugin? pluginOverride,
  }) async {
    final plugin = pluginOverride ?? _instance.flutterLocalNotificationsPlugin;
    final reminderId = slotReminderId(medicationId, day, slot);
    final snoozeId = snoozeNotificationId(medicationId, day, slot);
    try {
      await plugin.cancel(reminderId);
    } catch (_) {}
    try {
      await plugin.cancel(snoozeId);
    } catch (_) {}
  }

  /// Schedules with `exactAllowWhileIdle` only when OS permits exact alarms;
  /// otherwise falls back directly to `inexactAllowWhileIdle` so reminders
  /// never fail unnecessarily on Android 12–15 devices.
  static Future<bool> _zonedScheduleWithFallback({
    required FlutterLocalNotificationsPlugin plugin,
    required int id,
    required String title,
    required String body,
    required tz.TZDateTime scheduledDate,
    required NotificationDetails details,
    required String payload,
  }) async {
    bool useExact = false;
    try {
      final androidPlugin = plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      if (androidPlugin != null) {
        useExact = await androidPlugin.canScheduleExactNotifications() ?? false;
      }
    } catch (_) {
      useExact = false;
    }

    if (useExact) {
      try {
        await plugin.zonedSchedule(
          id,
          title,
          body,
          scheduledDate,
          details,
          payload: payload,
          androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
          uiLocalNotificationDateInterpretation:
              UILocalNotificationDateInterpretation.absoluteTime,
        );
        return true;
      } catch (exactError) {
        debugPrint(
          'Exact alarm scheduling failed ($exactError); falling back to inexactAllowWhileIdle',
        );
      }
    }

    try {
      await plugin.zonedSchedule(
        id,
        title,
        body,
        scheduledDate,
        details,
        payload: payload,
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
      );
      return true;
    } catch (inexactError) {
      debugPrint('Inexact alarm scheduling also failed: $inexactError');
      return false;
    }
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
        await cancelSlotNotifications(
          medicationId: medId,
          day: day,
          slot: slot,
          pluginOverride: flutterLocalNotificationsPlugin,
        );
      }
    }
  }

  static String get remindersEnabledKey =>
      UserStorage.key('medication_reminders_enabled');

  static Future<bool> areRemindersEnabled() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(remindersEnabledKey) ?? true;
    } catch (_) {
      return true;
    }
  }

  Future<void> cancelAllReminders() async {
    try {
      await flutterLocalNotificationsPlugin.cancelAll();
    } catch (e) {
      debugPrint('Failed to cancel medication reminders: $e');
    }
  }

  /// Checks OS permission on app resume; if enabled, clears any warning banner
  /// and reschedules saved medication reminders automatically.
  Future<void> recheckPermissionAndReschedule(List<dynamic> medicines) async {
    if (!await areRemindersEnabled()) {
      permissionWarningNotifier.value = false;
      return;
    }
    final enabled = await areOsNotificationsEnabled();
    if (enabled) {
      _userDismissedWarning = false;
      permissionWarningNotifier.value = false;
      await scheduleMedicationReminders(medicines, promptIfDenied: false);
    } else if (!_userDismissedWarning) {
      permissionWarningNotifier.value = true;
    }
  }

  Future<bool> scheduleMedicationReminders(
    List<dynamic> medicines, {
    bool promptIfDenied = true,
  }) async {
    if (!await areRemindersEnabled()) {
      await cancelAllReminders();
      permissionWarningNotifier.value = false;
      debugPrint('Medication reminders paused by user preference; skipping schedule.');
      return true;
    }

    if (!_initialized) {
      await init();
    }

    bool notificationsAllowed = await areOsNotificationsEnabled();
    if (!notificationsAllowed && promptIfDenied) {
      notificationsAllowed = await requestPermissions();
    }
    if (!notificationsAllowed) {
      if (!_userDismissedWarning) {
        permissionWarningNotifier.value = true;
      }
      debugPrint('OS notifications disabled; showing non-blocking banner.');
      return false;
    }

    // Clear previously scheduled alarms so deleted or expired courses do not accumulate.
    await flutterLocalNotificationsPlugin.cancelAll();

    final tz.TZDateTime now = tz.TZDateTime.now(tz.local);
    final DateTime today = DateTime(now.year, now.month, now.day);
    bool anyFailedAfterFallback = false;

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

          final int notificationId = slotReminderId(medId, day, slot);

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

          final scheduled = await _zonedScheduleWithFallback(
            plugin: flutterLocalNotificationsPlugin,
            id: notificationId,
            title: title,
            body: body,
            scheduledDate: scheduledDate,
            details: NotificationDetails(android: _buildDoseNotificationDetails()),
            payload: payload,
          );
          if (!scheduled) {
            anyFailedAfterFallback = true;
          }
        }
      }
    }
    if (anyFailedAfterFallback) {
      if (!_userDismissedWarning) {
        permissionWarningNotifier.value = true;
      }
    } else {
      _userDismissedWarning = false;
      permissionWarningNotifier.value = false;
    }
    await _debugLogPendingNotifications(
      flutterLocalNotificationsPlugin,
      'after_reschedule',
    );
    return !anyFailedAfterFallback;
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

    await _zonedScheduleWithFallback(
      plugin: flutterLocalNotificationsPlugin,
      id: 999999,
      title: 'CareSense Test Reminder (500 mg)',
      body: 'Take 1 dose of CareSense Demo Med (500 mg) — After meal',
      scheduledDate: scheduledDate,
      details: NotificationDetails(android: _buildDoseNotificationDetails()),
      payload: payload,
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
