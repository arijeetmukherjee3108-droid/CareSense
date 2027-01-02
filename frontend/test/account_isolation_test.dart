import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/user_storage.dart';
import 'package:frontend/screens/history_screen.dart';
import 'package:frontend/screens/prescription_history_screen.dart';
import 'package:frontend/services/dose_log_service.dart';
import 'package:frontend/services/history_service.dart';
import 'package:frontend/services/sync_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  tearDown(() {
    UserStorage.debugUidOverride = null;
  });

  test(
      'Switching from userA to userB isolates meds, dose logs, screenings, prescriptions, and profile; switching back restores userA',
      () async {
    SharedPreferences.setMockInitialValues({'is_dark_mode': true});
    final prefs = await SharedPreferences.getInstance();

    // --- Account A ---
    UserStorage.debugUidOverride = 'userA';
    await UserStorage.activateUser(prefs, uid: 'userA');

    await prefs.setString(
      UserStorage.key('saved_medications'),
      jsonEncode([
        {
          'id': '11111111-1111-4111-8111-111111111111',
          'name': 'Metformin 500mg',
          'schedule_type': 'daily',
          'slot_doses': {'morning': 1},
        },
      ]),
    );
    await prefs.setString(
      UserStorage.key('saved_prescriptions'),
      jsonEncode([
        {
          'date': '2026-12-30T09:00:00Z',
          'imagePath': '',
          'medicines': [
            {'name': 'Metformin 500mg'},
          ],
        },
      ]),
    );
    await DoseLogService.recordDoseLog(
      medicationId: '11111111-1111-4111-8111-111111111111',
      slot: 'morning',
      doseAmount: '1',
      status: 'taken',
      scheduledFor: DateTime(2026, 12, 31, 8, 0),
    );
    await HistoryService.saveResult({
      'predicted_class': 'Nevus',
      'risk_level': 'Low',
      'confidence': 0.91,
      'timestamp': '2026-12-31T08:30:00Z',
    });
    await SyncService.saveLocalProfile(
      uid: 'userA',
      drugAllergies: ['Penicillin'],
      bloodGroup: 'O+',
    );

    // Sign out Account A
    final ticksBeforeSignOut = UserStorage.accountChangedTick.value;
    await UserStorage.clearActiveSession(prefs);
    expect(UserStorage.accountChangedTick.value, ticksBeforeSignOut + 1);
    expect(prefs.getBool('is_dark_mode'), isTrue);

    // --- Account B ---
    UserStorage.debugUidOverride = 'userB';
    await UserStorage.activateUser(prefs, uid: 'userB');

    expect(prefs.getString(UserStorage.key('saved_medications')), isNull);
    expect(prefs.getString(UserStorage.key('saved_prescriptions')), isNull);
    expect(await DoseLogService.getDoseLogs(), isEmpty);
    expect(await HistoryService.getHistory(), isEmpty);
    final profileB = await SyncService.loadLocalProfile(uid: 'userB');
    expect(profileB['drug_allergies'], isEmpty);
    expect(profileB['blood_group'], isNull);

    // --- Switch back to Account A ---
    UserStorage.debugUidOverride = 'userA';
    final switched = await UserStorage.activateUser(prefs, uid: 'userA');
    expect(switched, isTrue);

    final medsA =
        jsonDecode(prefs.getString(UserStorage.key('saved_medications')) ?? '[]')
            as List;
    expect(medsA.length, 1);
    expect((medsA.first as Map)['name'], 'Metformin 500mg');
    expect((await DoseLogService.getDoseLogs()).length, 1);
    expect((await HistoryService.getHistory()).length, 1);
    expect((await SyncService.loadLocalProfile(uid: 'userA'))['blood_group'], 'O+');
  });

  test(
      'Brand-new account never inherits legacy unscoped saved_medications, dose_logs, or history',
      () async {
    SharedPreferences.setMockInitialValues({
      'saved_medications': jsonEncode([
        {'id': 'legacy-1', 'name': 'Old Account Med'},
      ]),
      'dose_logs': jsonEncode([
        {'id': 'legacy-log', 'medication_id': 'legacy-1'},
      ]),
      'screening_history': jsonEncode([
        {'predicted_class': 'Old Scan'},
      ]),
      'saved_prescriptions': jsonEncode([
        {'medicines': [{'name': 'Old Rx'}]},
      ]),
      'user_drug_allergies': jsonEncode(['Aspirin']),
      'is_dark_mode': false,
    });
    final prefs = await SharedPreferences.getInstance();

    UserStorage.debugUidOverride = 'brandNewUser';
    await UserStorage.activateUser(prefs, uid: 'brandNewUser');

    expect(prefs.getString(UserStorage.key('saved_medications')), isNull);
    expect(prefs.getString(UserStorage.key('saved_prescriptions')), isNull);
    expect(await DoseLogService.getDoseLogs(), isEmpty);
    expect(await HistoryService.getHistory(), isEmpty);
    final newProfile = await SyncService.loadLocalProfile(uid: 'brandNewUser');
    expect(newProfile['drug_allergies'], isEmpty);
  });

  test(
      'clearUserData removes only userB keys and walkthrough flags while keeping userA and global dark mode intact',
      () async {
    SharedPreferences.setMockInitialValues({
      'is_dark_mode': true,
      'walkthrough_enabled_userA': true,
      'walkthrough_seen_userA_home': true,
      'walkthrough_enabled_userB': true,
      'walkthrough_seen_userB_home': true,
      'walkthrough_seen_userB_meds': true,
    });
    final prefs = await SharedPreferences.getInstance();

    UserStorage.debugUidOverride = 'userA';
    await prefs.setString(
      UserStorage.key('saved_medications'),
      jsonEncode([{'id': 'med-a', 'name': 'Med A'}]),
    );
    await prefs.setString(
      UserStorage.key('saved_prescriptions'),
      jsonEncode([{'medicines': [{'name': 'Med A'}]}]),
    );
    await DoseLogService.recordDoseLog(
      medicationId: 'med-a',
      slot: 'morning',
      doseAmount: '1',
      status: 'taken',
      scheduledFor: DateTime(2026, 12, 31, 8, 0),
    );
    await HistoryService.saveResult({'predicted_class': 'Scan A'});

    UserStorage.debugUidOverride = 'userB';
    await prefs.setString(
      UserStorage.key('saved_medications'),
      jsonEncode([{'id': 'med-b', 'name': 'Med B'}]),
    );
    await prefs.setString(
      UserStorage.key('saved_prescriptions'),
      jsonEncode([{'medicines': [{'name': 'Med B'}]}]),
    );
    await DoseLogService.recordDoseLog(
      medicationId: 'med-b',
      slot: 'night',
      doseAmount: '1',
      status: 'taken',
      scheduledFor: DateTime(2026, 12, 31, 21, 0),
    );
    await HistoryService.saveResult({'predicted_class': 'Scan B'});

    // Delete ONLY userB's data.
    await UserStorage.clearUserData(prefs, uid: 'userB');

    // userB is wiped (including walkthrough flags).
    expect(prefs.getString(UserStorage.key('saved_medications', uid: 'userB')), isNull);
    expect(prefs.getString(UserStorage.key('saved_prescriptions', uid: 'userB')), isNull);
    expect(await DoseLogService.getDoseLogs(), isEmpty);
    expect(await HistoryService.getHistory(), isEmpty);
    expect(prefs.getBool('walkthrough_enabled_userB'), isNull);
    expect(prefs.getBool('walkthrough_seen_userB_home'), isNull);
    expect(prefs.getBool('walkthrough_seen_userB_meds'), isNull);

    // userA + global is_dark_mode are 100% untouched.
    UserStorage.debugUidOverride = 'userA';
    expect(prefs.getBool('is_dark_mode'), isTrue);
    expect(prefs.getBool('walkthrough_enabled_userA'), isTrue);
    expect(prefs.getBool('walkthrough_seen_userA_home'), isTrue);
    expect(
      jsonDecode(prefs.getString(UserStorage.key('saved_medications')) ?? '[]'),
      hasLength(1),
    );
    expect(
      jsonDecode(prefs.getString(UserStorage.key('saved_prescriptions')) ?? '[]'),
      hasLength(1),
    );
    expect(await DoseLogService.getDoseLogs(), hasLength(1));
    expect(await HistoryService.getHistory(), hasLength(1));
  });

  testWidgets(
      'HistoryScreen and PrescriptionHistoryScreen show empty state for userB after userA saves records',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    UserStorage.debugUidOverride = 'userA';
    final prefs = await SharedPreferences.getInstance();
    await HistoryService.saveResult({
      'predicted_class': 'Melanocytic nevus',
      'risk_level': 'Low',
      'confidence': 0.9,
      'timestamp': '2026-12-31T08:00:00Z',
    });
    await prefs.setString(
      UserStorage.key('saved_prescriptions'),
      jsonEncode([
        {
          'date': '2026-12-31T09:00:00Z',
          'imagePath': '',
          'medicines': [
            {'name': 'UserA Med'},
          ],
        },
      ]),
    );

    UserStorage.debugUidOverride = 'userB';
    await tester.pumpWidget(const MaterialApp(home: HistoryScreen()));
    await tester.pumpAndSettle();
    expect(find.text('Melanocytic nevus'), findsNothing);

    await tester.pumpWidget(
      const MaterialApp(home: PrescriptionHistoryScreen()),
    );
    await tester.pumpAndSettle();
    expect(find.text('UserA Med'), findsNothing);
  });
}
