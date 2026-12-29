import 'package:flutter/material.dart' show TimeOfDay;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/screens/meds_calendar_screen.dart';
import 'package:frontend/services/dose_log_service.dart';
import 'package:frontend/services/notification_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DoseLogService.computeAdherenceSummary', () {
    test('calculates expected/taken/skipped/missed and excludes SOS & needs_review', () {
      final now = DateTime(2026, 12, 27, 12, 0);
      final medications = [
        {
          'id': 'med-daily',
          'name': 'Paracetamol',
          'dosage': '500 mg',
          'schedule_type': 'daily',
          'slot_doses': {'morning': '1', 'night': '1'},
          'start_date': '2026-12-25',
          'duration_days': 5,
        },
        {
          'id': 'med-sos',
          'name': 'Cetirizine',
          'dosage': '10 mg',
          'schedule_type': 'as_needed',
          'slot_doses': <String, String>{},
          'start_date': '2026-12-25',
          'duration_days': null,
        },
        {
          'id': 'med-review',
          'name': 'Mystery',
          'dosage': null,
          'schedule_type': 'needs_review',
          'slot_doses': <String, String>{},
          'start_date': '2026-12-25',
          'duration_days': 3,
        },
      ];

      // 3 active days (Dec 25, 26, 27) * 2 slots = 6 expected doses
      final logs = [
        {
          'id': 'l1',
          'medication_id': 'med-daily',
          'slot': 'morning',
          'dose_amount': '1',
          'status': 'taken',
          'scheduled_for': '2026-12-25T08:00:00+05:30',
          'logged_at': '2026-12-25T08:05:00+05:30',
        },
        {
          'id': 'l2',
          'medication_id': 'med-daily',
          'slot': 'night',
          'dose_amount': '1',
          'status': 'skipped',
          'scheduled_for': '2026-12-25T21:00:00+05:30',
          'logged_at': '2026-12-25T21:10:00+05:30',
        },
        {
          'id': 'l3',
          'medication_id': 'med-daily',
          'slot': 'morning',
          'dose_amount': '1',
          'status': 'taken',
          'scheduled_for': '2026-12-26T08:00:00+05:30',
          'logged_at': '2026-12-26T08:02:00+05:30',
        },
        {
          'id': 'l4',
          'medication_id': 'med-sos',
          'slot': 'as_needed',
          'dose_amount': '1',
          'status': 'taken',
          'scheduled_for': null,
          'logged_at': '2026-12-26T15:00:00+05:30',
        },
      ];

      // 5 due doses by Dec 27 12:00 (Dec 27 night at 21:00 is not yet >2h overdue)
      final summary = DoseLogService.computeAdherenceSummary(
        medications,
        logs,
        days: 7,
        now: now,
      );

      expect(summary.expectedDoses, 5);
      expect(summary.takenDoses, 2);
      expect(summary.skippedDoses, 1);
      expect(summary.missedDoses, 2);
      expect(summary.adherencePercent, closeTo(40.0, 0.01));
    });

    test('caps expected doses at duration_days for completed course', () {
      final now = DateTime(2026, 12, 30, 10, 0);
      final medications = [
        {
          'id': 'med-short',
          'name': 'Azithromycin',
          'schedule_type': 'daily',
          'slot_doses': {'morning': '1'},
          'start_date': '2026-12-25',
          'duration_days': 3, // Dec 25, 26, 27 only
        },
      ];

      final summary = DoseLogService.computeAdherenceSummary(
        medications,
        const [],
        days: 7,
        now: now,
      );

      expect(summary.expectedDoses, 3);
      expect(summary.missedDoses, 3);
      expect(summary.adherencePercent, 0.0);
    });

    test('excludes completed courses older than rolling 7-day and 30-day windows', () {
      final now = DateTime(2026, 12, 28, 10, 30);
      final medications = [
        {
          // Last dose Dec 18 (10 days ago) -> outside 7d, inside 30d
          'id': 'med-10d-ago',
          'name': 'Course10Days',
          'schedule_type': 'daily',
          'slot_doses': {'morning': '1'},
          'start_date': '2026-12-16',
          'duration_days': 3,
        },
        {
          // Last dose Nov 20 (38 days ago) -> outside both 7d and 30d
          'id': 'med-38d-ago',
          'name': 'OldCourse',
          'schedule_type': 'daily',
          'slot_doses': {'morning': '1'},
          'start_date': '2026-11-18',
          'duration_days': 3,
        },
      ];

      final summary7 = DoseLogService.computeAdherenceSummary(
        medications,
        const [],
        days: 7,
        now: now,
      );
      expect(summary7.expectedDoses, 0);
      expect(summary7.missedDoses, 0);
      expect(summary7.adherencePercent, isNull);

      final summary30 = DoseLogService.computeAdherenceSummary(
        medications,
        const [],
        days: 30,
        now: now,
      );
      expect(summary30.expectedDoses, 3);
      expect(summary30.missedDoses, 3);
      expect(summary30.adherencePercent, 0.0);
    });
  });

  group('DoseLogService.buildAdherenceCsv', () {
    test('emits header and escapes commas and quotes per RFC-4180', () {
      final medications = [
        {
          'id': 'm1',
          'name': 'Drug, "Special"',
          'dosage': '500 mg',
          'schedule_type': 'daily',
          'slot_doses': {'morning': '1'},
        },
      ];
      final logs = [
        {
          'medication_id': 'm1',
          'slot': 'morning',
          'dose_amount': '1',
          'scheduled_for': '2026-12-27T08:00:00+05:30',
          'status': 'taken',
          'logged_at': '2026-12-27T08:02:00+05:30',
        },
      ];

      final csv = DoseLogService.buildAdherenceCsv(
        patientName: 'Rao, Ananya',
        medications: medications,
        logs: logs,
        rangeLabel: 'Last 7 days',
      );

      final lines = csv.trim().split('\n');
      expect(
        lines[0],
        'patient_name,range,medication_name,dosage,schedule_type,slot,dose_amount,scheduled_for,status,logged_at',
      );
      expect(
        lines[1],
        '"Rao, Ananya",Last 7 days,"Drug, ""Special""",500 mg,daily,morning,1,2026-12-27T08:00:00+05:30,taken,2026-12-27T08:02:00+05:30',
      );
    });
  });

  group('DoseLogService storage', () {
    test('recordDoseLog creates UUID, sets synced=false, and updates same slot+day', () async {
      SharedPreferences.setMockInitialValues({});
      final scheduled = DateTime(2026, 12, 27, 8, 0);

      final first = await DoseLogService.recordDoseLog(
        medicationId: 'med-1',
        slot: 'morning',
        doseAmount: '0.5',
        status: 'skipped',
        scheduledFor: scheduled,
        loggedAt: DateTime(2026, 12, 27, 8, 5),
        userId: 'uid-abc',
      );

      expect(first['id'], isA<String>());
      expect((first['id'] as String).length, 36);
      expect(first['synced'], false);
      expect(first['status'], 'skipped');

      final updated = await DoseLogService.recordDoseLog(
        medicationId: 'med-1',
        slot: 'morning',
        doseAmount: '0.5',
        status: 'taken',
        scheduledFor: scheduled,
        loggedAt: DateTime(2026, 12, 27, 8, 12),
        userId: 'uid-abc',
      );

      expect(updated['id'], first['id']);
      expect(updated['status'], 'taken');

      final allLogs = await DoseLogService.getDoseLogs();
      expect(allLogs.length, 1);
      expect(allLogs.first['status'], 'taken');
      expect(allLogs.first['dose_amount'], '0.5');
      expect(allLogs.first['synced'], false);
    });
  });

  group('formatDoseQuantity', () {
    test('formats clean numbers and infers unit from dosageText', () {
      expect(formatDoseQuantity(1), '1 tablet');
      expect(formatDoseQuantity(1.0), '1 tablet');
      expect(formatDoseQuantity(1.5), '1.5 tablets');
      expect(formatDoseQuantity(2), '2 tablets');
      expect(formatDoseQuantity(5, dosageText: '5 ml syrup'), '5 ml');
      expect(formatDoseQuantity(1, dosageText: '500 mg capsule'), '1 capsule');
      expect(formatDoseQuantity(2, dosageText: 'cap 250mg'), '2 capsules');
      expect(formatDoseQuantity(2, dosageText: 'eye drops'), '2 drops');
      expect(formatDoseQuantity(1, dosageText: '1 sachet'), '1 sachet');
      expect(formatDoseQuantity(2, dosageText: 'nasal spray'), '2 puffs');
    });
  });

  group('isTimeValidForSlot & clampTimeToSlot', () {
    test('rejects out-of-range times and accepts slot boundary values', () {
      // Morning: 05:00 - 11:59
      expect(isTimeValidForSlot('morning', const TimeOfDay(hour: 4, minute: 59)), false);
      expect(isTimeValidForSlot('morning', const TimeOfDay(hour: 5, minute: 0)), true);
      expect(isTimeValidForSlot('morning', const TimeOfDay(hour: 11, minute: 59)), true);
      expect(isTimeValidForSlot('morning', const TimeOfDay(hour: 18, minute: 0)), false);

      // Afternoon: 12:00 - 16:59
      expect(isTimeValidForSlot('afternoon', const TimeOfDay(hour: 11, minute: 59)), false);
      expect(isTimeValidForSlot('afternoon', const TimeOfDay(hour: 12, minute: 0)), true);
      expect(isTimeValidForSlot('afternoon', const TimeOfDay(hour: 16, minute: 59)), true);
      expect(isTimeValidForSlot('afternoon', const TimeOfDay(hour: 17, minute: 0)), false);

      // Evening: 17:00 - 19:59
      expect(isTimeValidForSlot('evening', const TimeOfDay(hour: 16, minute: 59)), false);
      expect(isTimeValidForSlot('evening', const TimeOfDay(hour: 17, minute: 0)), true);
      expect(isTimeValidForSlot('evening', const TimeOfDay(hour: 19, minute: 59)), true);
      expect(isTimeValidForSlot('evening', const TimeOfDay(hour: 20, minute: 0)), false);

      // Night: 20:00 - 23:59
      expect(isTimeValidForSlot('night', const TimeOfDay(hour: 8, minute: 0)), false);
      expect(isTimeValidForSlot('night', const TimeOfDay(hour: 19, minute: 59)), false);
      expect(isTimeValidForSlot('night', const TimeOfDay(hour: 20, minute: 0)), true);
      expect(isTimeValidForSlot('night', const TimeOfDay(hour: 23, minute: 59)), true);

      // Clamping out-of-range values
      expect(
        clampTimeToSlot('morning', const TimeOfDay(hour: 18, minute: 0)),
        const TimeOfDay(hour: 11, minute: 59),
      );
      expect(
        clampTimeToSlot('night', const TimeOfDay(hour: 8, minute: 0)),
        const TimeOfDay(hour: 20, minute: 0),
      );
    });
  });

  group('getDoseActionWindow', () {
    test('returns upcoming, active, or missed based on time-slot window', () {
      final now = DateTime(2026, 12, 28, 10, 30);

      // Future day -> upcoming
      expect(
        getDoseActionWindow(DateTime(2026, 12, 29, 8, 0), now: now),
        DoseActionWindow.upcoming,
      );
      // Later today (>30m away, 9:00 PM at 10:30 AM) -> upcoming
      expect(
        getDoseActionWindow(DateTime(2026, 12, 28, 21, 0), now: now),
        DoseActionWindow.upcoming,
      );
      // 20 minutes before scheduled time -> active
      expect(
        getDoseActionWindow(DateTime(2026, 12, 28, 10, 50), now: now),
        DoseActionWindow.active,
      );
      // 1 hour after scheduled time -> active
      expect(
        getDoseActionWindow(DateTime(2026, 12, 28, 9, 30), now: now),
        DoseActionWindow.active,
      );
      // >2 hours after scheduled time -> missed
      expect(
        getDoseActionWindow(DateTime(2026, 12, 28, 8, 0), now: now),
        DoseActionWindow.missed,
      );
      // Yesterday -> missed
      expect(
        getDoseActionWindow(DateTime(2026, 12, 27, 21, 0), now: now),
        DoseActionWindow.missed,
      );
      // Exactly 3 calendar days ago -> still missed (editable)
      expect(
        getDoseActionWindow(DateTime(2026, 12, 25, 8, 0), now: now),
        DoseActionWindow.missed,
      );
      // 4 calendar days ago -> locked
      expect(
        getDoseActionWindow(DateTime(2026, 12, 24, 21, 0), now: now),
        DoseActionWindow.locked,
      );
      // SOS / as-needed meds stay exempt from the 3-day lock
      expect(
        getDoseActionWindow(
          DateTime(2026, 12, 20, 8, 0),
          now: now,
          isAsNeeded: true,
        ),
        isNot(DoseActionWindow.locked),
      );
    });
  });

  group('retroactive dose logging & CSV export', () {
    test('omits taken_at and exports Retroactive for late logs while keeping active timestamps', () async {
      SharedPreferences.setMockInitialValues({});
      final meds = [
        {
          'id': 'med-r',
          'name': 'Dolo',
          'dosage': '650 mg',
          'schedule_type': 'daily',
          'slot_doses': {'morning': '1'},
        },
      ];

      final lateLog = await DoseLogService.recordDoseLog(
        medicationId: 'med-r',
        slot: 'morning',
        doseAmount: '1',
        status: 'taken',
        scheduledFor: DateTime(2026, 12, 27, 8, 0),
        loggedAt: DateTime(2026, 12, 28, 12, 25),
        isRetroactive: true,
      );
      expect(lateLog['taken_at'], isNull);
      expect(lateLog['is_retroactive'], isTrue);

      final activeLog = await DoseLogService.recordDoseLog(
        medicationId: 'med-r',
        slot: 'morning',
        doseAmount: '1',
        status: 'taken',
        scheduledFor: DateTime(2026, 12, 28, 8, 0),
        loggedAt: DateTime(2026, 12, 28, 8, 15),
        isRetroactive: false,
      );
      expect(activeLog['taken_at'], isNotNull);
      expect(activeLog.containsKey('is_retroactive'), isFalse);

      final csv = DoseLogService.buildAdherenceCsv(
        patientName: 'Arijeet',
        medications: meds,
        logs: [lateLog, activeLog],
        rangeLabel: 'Last 7 days',
      );
      final lines = csv.trim().split('\n');
      expect(lines[1].endsWith(',taken,Retroactive'), isTrue);
      expect(lines[2].endsWith(',taken,Retroactive'), isFalse);
      expect(lines[2], contains('08:15:00'));
    });
  });

  group('isDoseMissed', () {
    test('flags previous day and >2h overdue today, not upcoming doses', () {
      final now = DateTime(2026, 12, 27, 12, 0);
      expect(isDoseMissed(DateTime(2026, 12, 26, 21, 0), now: now), true);
      expect(isDoseMissed(DateTime(2026, 12, 27, 9, 59), now: now), true);
      expect(isDoseMissed(DateTime(2026, 12, 27, 10, 0), now: now), false);
      expect(isDoseMissed(DateTime(2026, 12, 27, 21, 0), now: now), false);
      expect(isDoseMissed(DateTime(2026, 12, 28, 8, 0), now: now), false);
    });
  });

  group('snoozeNotificationId & snoozed_until', () {
    test('isSnoozeActive expires untouched snoozed doses into Missed past cutoff', () {
      final scheduled = DateTime(2026, 12, 28, 13, 30);
      final snoozedUntil = DateTime(2026, 12, 28, 13, 45);
      final log = {
        'status': 'snoozed',
        'snoozed_until': DoseLogService.formatIsoWithOffset(snoozedUntil),
      };

      // Active right after snoozing (1:35 PM) and at 2:00 PM
      expect(isSnoozeActive(log, scheduled, DateTime(2026, 12, 28, 13, 35)), isTrue);
      expect(isSnoozeActive(log, scheduled, DateTime(2026, 12, 28, 14, 0)), isTrue);
      // Still active within scheduledFor + 2h (3:30 PM > 2:15 PM snoozedUntil + 30m)
      expect(isSnoozeActive(log, scheduled, DateTime(2026, 12, 28, 15, 30)), isTrue);
      // Expired at 3:31 PM and 7:45 PM -> falls back to Missed
      expect(isSnoozeActive(log, scheduled, DateTime(2026, 12, 28, 15, 31)), isFalse);
      expect(isSnoozeActive(log, scheduled, DateTime(2026, 12, 28, 19, 45)), isFalse);

      // Late snooze: 3:20 PM -> snoozedUntil 3:35 PM -> stays active until 4:05 PM
      final lateSnoozeLog = {
        'status': 'snoozed',
        'snoozed_until': DoseLogService.formatIsoWithOffset(
          DateTime(2026, 12, 28, 15, 35),
        ),
      };
      expect(isSnoozeActive(lateSnoozeLog, scheduled, DateTime(2026, 12, 28, 4 + 12, 0)), isTrue);
      expect(isSnoozeActive(lateSnoozeLog, scheduled, DateTime(2026, 12, 28, 4 + 12, 6)), isFalse);

      // Null snoozed_until falls back to scheduledFor + 2h
      final nullSnoozeLog = {'status': 'snoozed'};
      expect(isSnoozeActive(nullSnoozeLog, scheduled, DateTime(2026, 12, 28, 15, 29)), isTrue);
      expect(isSnoozeActive(nullSnoozeLog, scheduled, DateTime(2026, 12, 28, 15, 31)), isFalse);
    });

    test('two different meds in the same slot get distinct non-colliding reminder and snooze IDs', () {
      final d = DateTime(2026, 12, 28, 13, 30);
      final idA = NotificationService.slotReminderId('combiflam-id', d, 'afternoon');
      final idB = NotificationService.slotReminderId('djsjka-id', d, 'afternoon');
      final snoozeA = NotificationService.snoozeNotificationId('combiflam-id', d, 'afternoon');
      final snoozeB = NotificationService.snoozeNotificationId('djsjka-id', d, 'afternoon');

      expect(idA, isPositive);
      expect(idB, isPositive);
      expect(snoozeA, isPositive);
      expect(snoozeB, isPositive);
      expect({idA, idB, snoozeA, snoozeB}.length, 4);
    });

    test('snooze ID is deterministic per (medicationId, day, slot) and distinct from main ID', () {
      final d = DateTime(2026, 12, 27, 8, 0);
      final id1 = NotificationService.snoozeNotificationId('med-1', d, 'morning');
      final id2 = NotificationService.snoozeNotificationId('med-1', DateTime(2026, 12, 27, 22, 0), 'morning');
      final mainId = NotificationService.slotReminderId('med-1', d, 'morning');
      final otherDayId = NotificationService.snoozeNotificationId('med-1', DateTime(2026, 12, 28, 8, 0), 'morning');

      expect(id1, equals(id2));
      expect(id1, isNot(equals(mainId)));
      expect(id1, isNot(equals(otherDayId)));
    });

    test('recordDoseLog persists snoozed_until, clears it on taken, and increments changesTick', () async {
      SharedPreferences.setMockInitialValues({});
      final tickBefore = DoseLogService.changesTick.value;
      final snoozeTarget = DateTime(2026, 12, 27, 10, 6);

      final snoozed = await DoseLogService.recordDoseLog(
        medicationId: 'med-1',
        slot: 'morning',
        doseAmount: '1',
        status: 'snoozed',
        scheduledFor: DateTime(2026, 12, 27, 8, 0),
        loggedAt: DateTime(2026, 12, 27, 9, 51),
        snoozedUntil: snoozeTarget,
      );

      expect(snoozed['status'], 'snoozed');
      expect(snoozed['snoozed_until'], isNotNull);
      expect(DoseLogService.changesTick.value, tickBefore + 1);

      final taken = await DoseLogService.recordDoseLog(
        medicationId: 'med-1',
        slot: 'morning',
        doseAmount: '1',
        status: 'taken',
        scheduledFor: DateTime(2026, 12, 27, 8, 0),
        loggedAt: DateTime(2026, 12, 27, 9, 55),
      );

      expect(taken['status'], 'taken');
      expect(taken.containsKey('snoozed_until'), isFalse);
      expect(DoseLogService.changesTick.value, tickBefore + 2);
    });
  });

  group('isFutureCalendarDate', () {
    test('compares local calendar dates only', () {
      final now = DateTime(2026, 12, 27, 9, 15);
      expect(isFutureCalendarDate(DateTime(2026, 12, 26, 23, 59), now: now), false);
      expect(isFutureCalendarDate(DateTime(2026, 12, 27, 0, 0), now: now), false);
      expect(isFutureCalendarDate(DateTime(2026, 12, 27, 23, 59), now: now), false);
      expect(isFutureCalendarDate(DateTime(2026, 12, 28, 0, 1), now: now), true);
    });
  });
}
