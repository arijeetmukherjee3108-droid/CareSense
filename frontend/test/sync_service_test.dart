import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/sync_service.dart';

void main() {
  group('SyncService.mergeDoseLogs', () {
    test('marks confirmed synced_ids true and preserves unsynced local logs', () {
      final localLogs = [
        {
          'id': 'log-1',
          'medication_id': 'med-1',
          'slot': 'morning',
          'dose_amount': '1',
          'status': 'taken',
          'logged_at': '2026-12-27T08:05:00+05:30',
          'synced': false,
        },
        {
          'id': 'log-2',
          'medication_id': 'med-1',
          'slot': 'night',
          'dose_amount': '1',
          'status': 'taken', // newer local unsynced update
          'logged_at': '2026-12-27T21:10:00+05:30',
          'synced': false,
        },
      ];

      final cloudLogs = [
        {
          'id': 'log-2',
          'medication_id': 'med-1',
          'slot': 'night',
          'dose_amount': '1',
          'status': 'skipped', // stale cloud copy must NOT overwrite unsynced local
          'logged_at': '2026-12-27T21:00:00+05:30',
        },
        {
          'id': 'log-3',
          'medication_id': 'med-1',
          'slot': 'afternoon',
          'dose_amount': '0.5',
          'status': 'taken',
          'logged_at': '2026-12-26T13:05:00+05:30',
        },
      ];

      final merged = SyncService.mergeDoseLogs(
        localLogs,
        cloudLogs,
        confirmedSyncedIds: {'log-1'},
      );

      expect(merged.length, 3);
      final byId = {for (final l in merged) l['id'] as String: l};

      // Confirmed ID flips false -> true
      expect(byId['log-1']!['synced'], true);
      // Unsynced local log is preserved over stale cloud state
      expect(byId['log-2']!['status'], 'taken');
      expect(byId['log-2']!['synced'], false);
      // Pulled cloud-only log arrives with synced == true
      expect(byId['log-3']!['status'], 'taken');
      expect(byId['log-3']!['synced'], true);
    });
  });

  group('SyncService.mergeMedications & UUID assignment', () {
    test('deduplicates medications by id and adds new cloud entries', () {
      final local = [
        {
          'id': '11111111-1111-4111-8111-111111111111',
          'name': 'Paracetamol',
          'dosage': '500 mg',
          'schedule_type': 'daily',
          'slot_doses': {'morning': '1'},
          'slot_times': {'morning': '08:30'},
        },
      ];
      final cloud = [
        {
          'id': '11111111-1111-4111-8111-111111111111',
          'name': 'Paracetamol',
          'dosage': '650 mg',
          'schedule_type': 'daily',
          'slot_doses': {'morning': '1', 'night': '1'},
        },
        {
          'id': '22222222-2222-4222-8222-222222222222',
          'name': 'Cetirizine',
          'dosage': '10 mg',
          'schedule_type': 'as_needed',
          'slot_doses': <String, String>{},
        },
      ];

      final merged = SyncService.mergeMedications(local, cloud);
      expect(merged.length, 2);
      final byId = {for (final m in merged) m['id'] as String: m};
      expect(byId['11111111-1111-4111-8111-111111111111']!['dosage'], '650 mg');
      expect(byId['11111111-1111-4111-8111-111111111111']!['slot_times'], {'morning': '08:30'});
      expect(byId['22222222-2222-4222-8222-222222222222']!['schedule_type'], 'as_needed');
    });

    test('ensureMedicationUuids assigns UUIDs to legacy IDs only', () {
      int counter = 0;
      final out = SyncService.ensureMedicationUuids(
        [
          {'id': 'legacy-123', 'name': 'OldMed'},
          {'id': '33333333-3333-4333-8333-333333333333', 'name': 'NewMed'},
        ],
        idGenerator: () {
          counter++;
          return '00000000-0000-4000-8000-00000000000$counter';
        },
      );
      expect(counter, 1);
      expect(out[0]['id'], '00000000-0000-4000-8000-000000000001');
      expect(out[1]['id'], '33333333-3333-4333-8333-333333333333');
    });

    test('filterDeletedMedicationIds hides pending offline deletions', () {
      final cloud = [
        {'id': 'keep-1', 'name': 'Vitamin D3'},
        {'id': 'del-1', 'name': 'DeletedMed'},
      ];
      final filtered =
          SyncService.filterDeletedMedicationIds(cloud, {'del-1'});
      expect(filtered.length, 1);
      expect((filtered.first as Map)['id'], 'keep-1');
    });
  });

  group('SyncService queued follow-up sync', () {
    test('runs one follow-up sync when triggered again while mid-flight', () async {
      int runs = 0;
      final firstCompleter = Completer<void>();

      Future<SyncResult> fakeSync() async {
        runs++;
        if (runs == 1) {
          await firstCompleter.future;
        }
        return const SyncResult(success: true);
      }

      final f1 = SyncService.runQueuedForTest(fakeSync);
      // Trigger two overlapping calls while the first sync is still in flight
      final f2 = SyncService.runQueuedForTest(fakeSync);
      final f3 = SyncService.runQueuedForTest(fakeSync);

      expect((await f2).success, false);
      expect((await f3).success, false);
      expect(runs, 1);

      firstCompleter.complete();
      await f1;
      // Allow the unawaited follow-up pass to complete
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(runs, 2);
    });

    test('timed-out or failing sync always exits syncing state to offline', () async {
      SyncService.statusNotifier.value = SyncState.syncing;

      final timedOut = await SyncService.runQueuedForTest(
        () async {
          await Future<void>.delayed(const Duration(seconds: 2));
          return const SyncResult(success: true);
        },
        timeout: const Duration(milliseconds: 30),
      );
      expect(timedOut.success, false);
      expect(SyncService.statusNotifier.value, SyncState.offline);

      SyncService.statusNotifier.value = SyncState.syncing;
      final failed = await SyncService.runQueuedForTest(
        () async => throw Exception('network down'),
      );
      expect(failed.success, false);
      expect(SyncService.statusNotifier.value, SyncState.offline);
    });
  });
}
