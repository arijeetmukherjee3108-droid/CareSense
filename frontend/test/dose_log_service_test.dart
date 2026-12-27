import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/screens/meds_calendar_screen.dart';
import 'package:frontend/services/dose_log_service.dart';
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

      final summary = DoseLogService.computeAdherenceSummary(
        medications,
        logs,
        days: 7,
        now: now,
      );

      expect(summary.expectedDoses, 6);
      expect(summary.takenDoses, 2);
      expect(summary.skippedDoses, 1);
      expect(summary.missedDoses, 3);
      expect(summary.adherencePercent, closeTo(33.333, 0.01));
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
