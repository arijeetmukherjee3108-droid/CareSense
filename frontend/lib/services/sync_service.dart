import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/widgets.dart';
import 'package:frontend/core/api_constants.dart';
import 'package:frontend/core/user_storage.dart';
import 'package:frontend/services/dose_log_service.dart';
import 'package:frontend/services/notification_service.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

enum SyncState { idle, syncing, synced, offline }

class SyncResult {
  final bool success;
  final int pushedMeds;
  final int pushedLogs;
  final int pulledMeds;
  final int pulledLogs;
  final String? message;

  const SyncResult({
    required this.success,
    this.pushedMeds = 0,
    this.pushedLogs = 0,
    this.pulledMeds = 0,
    this.pulledLogs = 0,
    this.message,
  });
}

class _SyncLifecycleObserver with WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      SyncService.syncAll();
    }
  }
}

class SyncService {
  static final ValueNotifier<SyncState> statusNotifier =
      ValueNotifier<SyncState>(SyncState.idle);
  static final ValueNotifier<int> syncCompletedTick = ValueNotifier<int>(0);

  static bool _isSyncing = false;
  static bool _syncPending = false;
  static bool _autoSyncStarted = false;
  static bool _wasOffline = false;
  static String? _lastAuthorizedUid;
  static bool _forceNextTokenRefresh = false;

  /// Marks the next authenticated request to call `getIdToken(true)` so a
  /// stale cached token from a prior account can never be sent.
  static void forceTokenRefreshForNextRequest() {
    _forceNextTokenRefresh = true;
  }

  static final _SyncLifecycleObserver _lifecycleObserver =
      _SyncLifecycleObserver();
  static StreamSubscription<User?>? _authSub;
  static StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  static Timer? _debounceTimer;
  static Timer? _retryTimer;

  static final RegExp _uuidV4Regex = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  static bool isValidUuid(String? id) =>
      id != null && _uuidV4Regex.hasMatch(id.trim());

  static const Duration _defaultSyncTimeout = Duration(seconds: 12);

  /// Generic queued-execution helper used by [syncAll] so overlapping triggers
  /// never drop a pending write or leave [statusNotifier] stuck in `syncing`.
  static Future<SyncResult> _executeWithQueue(
    Future<SyncResult> Function() action, {
    Duration timeout = _defaultSyncTimeout,
  }) async {
    if (_isSyncing) {
      _syncPending = true;
      return const SyncResult(
        success: false,
        message: 'Sync queued behind active sync.',
      );
    }

    _isSyncing = true;
    try {
      return await action().timeout(timeout);
    } on TimeoutException {
      _wasOffline = true;
      statusNotifier.value = SyncState.offline;
      debugPrint('[Sync] Timed out after ${timeout.inSeconds}s');
      return const SyncResult(
        success: false,
        message: 'Sync timed out — saved locally.',
      );
    } catch (e) {
      _wasOffline = true;
      statusNotifier.value = SyncState.offline;
      debugPrint('[Sync] Unexpected error in queued sync: $e');
      return const SyncResult(
        success: false,
        message: 'Offline — changes saved locally.',
      );
    } finally {
      _isSyncing = false;
      if (statusNotifier.value == SyncState.syncing) {
        statusNotifier.value = SyncState.offline;
      }
      if (_syncPending) {
        _syncPending = false;
        // Run one follow-up pass immediately so queued writes are never dropped.
        unawaited(_executeWithQueue(action, timeout: timeout));
      }
    }
  }

  /// Exposed for unit testing the `_isSyncing` / `_syncPending` queue & timeout contract.
  @visibleForTesting
  static Future<SyncResult> runQueuedForTest(
    Future<SyncResult> Function() action, {
    Duration timeout = _defaultSyncTimeout,
  }) =>
      _executeWithQueue(action, timeout: timeout);

  /// Idempotent app-wide auto-sync initializer. Call once in `main()`.
  static void startAutoSync() {
    if (_autoSyncStarted) return;
    _autoSyncStarted = true;

    // 1. App lifecycle listener: sync whenever the app resumes on any screen.
    try {
      WidgetsBinding.instance.addObserver(_lifecycleObserver);
    } catch (e) {
      debugPrint('[AutoSync] Could not attach lifecycle observer: $e');
    }

    // 2. Auth state listener: sync whenever a non-null Firebase user becomes active.
    try {
      _authSub = FirebaseAuth.instance.authStateChanges().listen((user) {
        if (user == null) {
          _lastAuthorizedUid = null;
          _forceNextTokenRefresh = true;
          unawaited(NotificationService().cancelAllReminders());
          resetInMemoryState();
          return;
        }
        if (_lastAuthorizedUid != null && _lastAuthorizedUid != user.uid) {
          _forceNextTokenRefresh = true;
          unawaited(NotificationService().cancelAllReminders());
          resetInMemoryState();
        }
        syncAll();
      });
    } catch (e) {
      debugPrint('[AutoSync] Auth listener unavailable: $e');
    }

    // 3. Connectivity listener (connectivity_plus v7 emits List<ConnectivityResult>).
    try {
      _connectivitySub = Connectivity()
          .onConnectivityChanged
          .listen((List<ConnectivityResult> results) async {
        final hasConnection =
            results.any((r) => r != ConnectivityResult.none);
        if (!hasConnection) {
          _wasOffline = true;
          if (statusNotifier.value != SyncState.syncing) {
            statusNotifier.value = SyncState.offline;
          }
          return;
        }

        final shouldSync = _wasOffline ||
            statusNotifier.value == SyncState.offline ||
            await _hasUnsyncedLogs();
        _wasOffline = false;
        if (!shouldSync) return;

        _debounceTimer?.cancel();
        _debounceTimer = Timer(const Duration(milliseconds: 1500), () {
          syncAll();
        });
      });
    } catch (e) {
      debugPrint('[AutoSync] Connectivity listener unavailable: $e');
    }

    // 4. Smart foreground retry timer: only fires when offline or unsynced logs exist.
    _retryTimer = Timer.periodic(const Duration(seconds: 45), (_) async {
      User? user;
      try {
        user = FirebaseAuth.instance.currentUser;
      } catch (_) {
        return;
      }
      if (user == null) return;

      final needsRetry = statusNotifier.value == SyncState.offline ||
          await _hasUnsyncedLogs();
      if (needsRetry) {
        syncAll();
      }
    });
  }

  static Future<void> disposeAutoSync() async {
    _debounceTimer?.cancel();
    _retryTimer?.cancel();
    await _authSub?.cancel();
    await _connectivitySub?.cancel();
    try {
      WidgetsBinding.instance.removeObserver(_lifecycleObserver);
    } catch (_) {}
    _authSub = null;
    _connectivitySub = null;
    _autoSyncStarted = false;
  }

  static Future<bool> _hasUnsyncedLogs() async {
    try {
      final logs = await DoseLogService.getDoseLogs();
      return logs.any((l) => l['synced'] != true);
    } catch (_) {
      return false;
    }
  }

  /// Pure helper: ensures every medication has a valid UUID string.
  static List<Map<String, dynamic>> ensureMedicationUuids(
    List<dynamic> rawMeds, {
    String Function()? idGenerator,
  }) {
    final gen = idGenerator ?? DoseLogService.generateUuidV4;
    final out = <Map<String, dynamic>>[];
    for (final raw in rawMeds) {
      if (raw is! Map) continue;
      final med = Map<String, dynamic>.from(raw);
      final existingId = med['id']?.toString().trim();
      if (!isValidUuid(existingId)) {
        med['id'] = gen();
      }
      out.add(med);
    }
    return out;
  }

  static String get pendingDeletedMedsKey =>
      UserStorage.key('pending_deleted_med_ids');

  /// Pure helper filtering out locally deleted IDs waiting for cloud deletion.
  static List<dynamic> filterDeletedMedicationIds(
    List<dynamic> cloudMeds,
    Set<String> pendingDeletedIds,
  ) {
    if (pendingDeletedIds.isEmpty) return cloudMeds;
    return cloudMeds.where((raw) {
      if (raw is! Map) return true;
      final id = raw['id']?.toString().trim() ?? '';
      return !pendingDeletedIds.contains(id);
    }).toList();
  }

  static Future<Set<String>> _loadPendingDeletedMedIds(
    SharedPreferences prefs,
  ) async {
    final list = prefs.getStringList(pendingDeletedMedsKey) ?? const [];
    return list.where((id) => id.trim().isNotEmpty).toSet();
  }

  static Future<void> _savePendingDeletedMedIds(
    SharedPreferences prefs,
    Set<String> ids,
  ) async {
    if (ids.isEmpty) {
      await prefs.remove(pendingDeletedMedsKey);
    } else {
      await prefs.setStringList(pendingDeletedMedsKey, ids.toList());
    }
  }

  /// Pure merge helper for medications.
  static List<Map<String, dynamic>> mergeMedications(
    List<dynamic> localMeds,
    List<dynamic> cloudMeds,
  ) {
    final Map<String, Map<String, dynamic>> byId = {};

    for (final raw in localMeds) {
      if (raw is! Map) continue;
      final med = Map<String, dynamic>.from(raw);
      final id = med['id']?.toString() ?? '';
      if (id.isNotEmpty) {
        byId[id] = med;
      }
    }

    for (final raw in cloudMeds) {
      if (raw is! Map) continue;
      final cloud = Map<String, dynamic>.from(raw);
      final id = cloud['id']?.toString() ?? '';
      if (id.isEmpty) continue;

      if (byId.containsKey(id)) {
        final merged = Map<String, dynamic>.from(byId[id]!);
        merged['name'] = cloud['name'] ?? merged['name'];
        merged['dosage'] = cloud['dosage'];
        merged['schedule_type'] =
            cloud['schedule_type'] ?? merged['schedule_type'];
        if (cloud['slot_doses'] is Map) {
          merged['slot_doses'] =
              Map<String, dynamic>.from(cloud['slot_doses'] as Map);
        }
        merged['meal_timing'] = cloud['meal_timing'] ?? merged['meal_timing'];
        merged['duration_days'] = cloud['duration_days'];
        merged['start_date'] = cloud['start_date'] ?? merged['start_date'];
        merged['needs_review'] = cloud['needs_review'] ?? merged['needs_review'];
        merged['notes'] = cloud['notes'] ?? merged['notes'];
        byId[id] = merged;
      } else {
        byId[id] = NotificationService.normalizeMedication(cloud);
      }
    }

    return byId.values.toList();
  }

  /// Pure merge helper for dose logs.
  static List<Map<String, dynamic>> mergeDoseLogs(
    List<dynamic> localLogs,
    List<dynamic> cloudLogs, {
    Set<String> confirmedSyncedIds = const {},
  }) {
    final Map<String, Map<String, dynamic>> byId = {};

    for (final raw in localLogs) {
      if (raw is! Map) continue;
      final log = Map<String, dynamic>.from(raw);
      final id = log['id']?.toString() ?? '';
      if (id.isEmpty) continue;
      if (confirmedSyncedIds.contains(id)) {
        log['synced'] = true;
      }
      byId[id] = log;
    }

    for (final raw in cloudLogs) {
      if (raw is! Map) continue;
      final cloud = Map<String, dynamic>.from(raw);
      final id = cloud['id']?.toString() ?? '';
      if (id.isEmpty) continue;

      final existingLocal = byId[id];
      if (existingLocal != null && existingLocal['synced'] != true) {
        continue;
      }

      cloud['synced'] = true;
      byId[id] = cloud;
    }

    final merged = byId.values.toList();
    merged.sort((a, b) {
      final ta =
          DateTime.tryParse((a['logged_at'] ?? '').toString()) ?? DateTime(1970);
      final tb =
          DateTime.tryParse((b['logged_at'] ?? '').toString()) ?? DateTime(1970);
      return tb.compareTo(ta);
    });
    return merged;
  }

  static Future<http.Response?> _authorizedRequest({
    required String method,
    required String url,
    Object? jsonBody,
  }) async {
    User? user;
    try {
      user = FirebaseAuth.instance.currentUser;
    } catch (_) {
      return null;
    }
    if (user == null) return null;

    Future<http.Response> sendWithToken(String token) async {
      final uri = Uri.parse(url);
      final headers = {
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
        'X-Pinggy-No-Screen': 'true',
        'User-Agent': 'CareSenseApp/1.0',
      };
      final bodyStr = jsonBody == null ? null : jsonEncode(jsonBody);
      switch (method.toUpperCase()) {
        case 'GET':
          return http
              .get(uri, headers: headers)
              .timeout(const Duration(seconds: 12));
        case 'POST':
          return http
              .post(uri, headers: headers, body: bodyStr)
              .timeout(const Duration(seconds: 12));
        case 'PUT':
          return http
              .put(uri, headers: headers, body: bodyStr)
              .timeout(const Duration(seconds: 12));
        case 'DELETE':
          return http
              .delete(uri, headers: headers)
              .timeout(const Duration(seconds: 12));
        default:
          throw UnsupportedError('Unsupported HTTP method: $method');
      }
    }

    final bool mustRefresh =
        _forceNextTokenRefresh || _lastAuthorizedUid != user.uid;
    _lastAuthorizedUid = user.uid;
    _forceNextTokenRefresh = false;

    final String? token = await user.getIdToken(mustRefresh);
    if (token == null || token.isEmpty) return null;

    http.Response resp = await sendWithToken(token);
    if (resp.statusCode == 401) {
      final String? refreshed = await user.getIdToken(true);
      if (refreshed != null && refreshed.isNotEmpty) {
        resp = await sendWithToken(refreshed);
      }
    }
    return resp;
  }

  static String profileCompletedKey(String? uid) =>
      UserStorage.key('profile_completed', uid: uid);

  static String profileCacheKey(String? uid) =>
      UserStorage.key('profile_cache', uid: uid);

  static String? get currentUidOrNull => UserStorage.currentUidOrNull;

  static Future<bool> isProfileCompletedLocally({String? uid}) async {
    final prefs = await SharedPreferences.getInstance();
    final effectiveUid = uid ?? currentUidOrNull;
    final perUser = prefs.getBool(profileCompletedKey(effectiveUid));
    if (perUser != null) return perUser;
    return prefs.getBool(UserStorage.key('is_onboarded', uid: effectiveUid)) ??
        false;
  }

  static List<String> _decodeStringList(String? raw) {
    if (raw == null || raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toList();
      }
    } catch (_) {}
    return [];
  }

  /// Loads cached profile fields for the active [uid] (strictly namespaced).
  /// Falls back to individual `UserStorage` keys when snapshot fields are empty.
  static Future<Map<String, dynamic>> loadLocalProfile({String? uid}) async {
    final prefs = await SharedPreferences.getInstance();
    final effectiveUid = uid ?? currentUidOrNull;

    final rawDob = prefs.getString(UserStorage.key('user_dob', uid: effectiveUid));
    final rawSex = prefs.getString(UserStorage.key('user_sex', uid: effectiveUid));
    final rawBlood = prefs.getString(
      UserStorage.key('user_blood_group', uid: effectiveUid),
    );
    final rawPhone =
        prefs.getString(UserStorage.key('user_phone', uid: effectiveUid));
    final keyAllergies = _decodeStringList(
      prefs.getString(UserStorage.key('user_drug_allergies', uid: effectiveUid)),
    );
    final keyConditions = _decodeStringList(
      prefs.getString(
        UserStorage.key('user_health_conditions', uid: effectiveUid),
      ),
    );
    final bool completed = prefs.getBool(profileCompletedKey(effectiveUid)) ??
        prefs.getBool(UserStorage.key('is_onboarded', uid: effectiveUid)) ??
        false;

    final fallback = <String, dynamic>{
      'date_of_birth': rawDob,
      'biological_sex': rawSex,
      'blood_group': rawBlood,
      'phone_number': rawPhone,
      'drug_allergies': keyAllergies,
      'health_conditions': keyConditions,
      'morning_dose_time': prefs.getString(
            UserStorage.key('morning_dose_time', uid: effectiveUid),
          ) ??
          '08:00',
      'afternoon_dose_time': prefs.getString(
            UserStorage.key('afternoon_dose_time', uid: effectiveUid),
          ) ??
          '13:30',
      'evening_dose_time': prefs.getString(
            UserStorage.key('evening_dose_time', uid: effectiveUid),
          ) ??
          '18:00',
      'night_dose_time': prefs.getString(
            UserStorage.key('night_dose_time', uid: effectiveUid),
          ) ??
          '21:00',
      'profile_completed': completed,
    };

    final cachedJson = prefs.getString(profileCacheKey(effectiveUid));
    if (cachedJson != null && cachedJson.isNotEmpty) {
      try {
        final decoded = jsonDecode(cachedJson);
        if (decoded is Map<String, dynamic>) {
          final snapAllergies = decoded['drug_allergies'] is List
              ? (decoded['drug_allergies'] as List)
                  .map((e) => e.toString().trim())
                  .where((e) => e.isNotEmpty)
                  .toList()
              : <String>[];
          final snapConditions = decoded['health_conditions'] is List
              ? (decoded['health_conditions'] as List)
                  .map((e) => e.toString().trim())
                  .where((e) => e.isNotEmpty)
                  .toList()
              : <String>[];

          return {
            ...fallback,
            ...decoded,
            'date_of_birth':
                (decoded['date_of_birth']?.toString().isNotEmpty == true)
                    ? decoded['date_of_birth']
                    : rawDob,
            'biological_sex':
                (decoded['biological_sex']?.toString().isNotEmpty == true)
                    ? decoded['biological_sex']
                    : rawSex,
            'blood_group':
                (decoded['blood_group']?.toString().isNotEmpty == true)
                    ? decoded['blood_group']
                    : rawBlood,
            'phone_number': decoded['phone_number'] ?? rawPhone,
            'drug_allergies':
                snapAllergies.isNotEmpty ? snapAllergies : keyAllergies,
            'health_conditions':
                snapConditions.isNotEmpty ? snapConditions : keyConditions,
          };
        }
      } catch (_) {}
    }

    return fallback;
  }

  static Future<void> saveLocalProfile({
    String? uid,
    String? dateOfBirth,
    String? biologicalSex,
    String? bloodGroup,
    String? phoneNumber,
    List<String>? drugAllergies,
    List<String>? healthConditions,
    String morningDoseTime = '08:00',
    String afternoonDoseTime = '13:30',
    String eveningDoseTime = '18:00',
    String nightDoseTime = '21:00',
    bool profileCompleted = true,
    bool preserveExistingWhenEmpty = false,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final effectiveUid = uid ?? currentUidOrNull;

    final dobKey = UserStorage.key('user_dob', uid: effectiveUid);
    final sexKey = UserStorage.key('user_sex', uid: effectiveUid);
    final bgKey = UserStorage.key('user_blood_group', uid: effectiveUid);
    final phoneKey = UserStorage.key('user_phone', uid: effectiveUid);
    final allergyKey = UserStorage.key('user_drug_allergies', uid: effectiveUid);
    final condKey = UserStorage.key('user_health_conditions', uid: effectiveUid);

    if (dateOfBirth != null && dateOfBirth.isNotEmpty) {
      await prefs.setString(dobKey, dateOfBirth);
    }
    if (biologicalSex != null && biologicalSex.isNotEmpty) {
      await prefs.setString(sexKey, biologicalSex);
    }
    if (bloodGroup != null && bloodGroup.isNotEmpty) {
      await prefs.setString(bgKey, bloodGroup);
    }
    if (phoneNumber != null) {
      await prefs.setString(phoneKey, phoneNumber);
    }
    List<String>? resolvedAllergies = drugAllergies;
    if (drugAllergies != null) {
      if (preserveExistingWhenEmpty && drugAllergies.isEmpty) {
        final existingA = _decodeStringList(prefs.getString(allergyKey));
        if (existingA.isNotEmpty) resolvedAllergies = existingA;
      }
      await prefs.setString(allergyKey, jsonEncode(resolvedAllergies));
    }
    List<String>? resolvedConditions = healthConditions;
    if (healthConditions != null) {
      if (preserveExistingWhenEmpty && healthConditions.isEmpty) {
        final existingC = _decodeStringList(prefs.getString(condKey));
        if (existingC.isNotEmpty) resolvedConditions = existingC;
      }
      await prefs.setString(condKey, jsonEncode(resolvedConditions));
    }
    await prefs.setString(
      UserStorage.key('morning_dose_time', uid: effectiveUid),
      morningDoseTime,
    );
    await prefs.setString(
      UserStorage.key('afternoon_dose_time', uid: effectiveUid),
      afternoonDoseTime,
    );
    await prefs.setString(
      UserStorage.key('evening_dose_time', uid: effectiveUid),
      eveningDoseTime,
    );
    await prefs.setString(
      UserStorage.key('night_dose_time', uid: effectiveUid),
      nightDoseTime,
    );

    await prefs.setBool(
      UserStorage.key('is_onboarded', uid: effectiveUid),
      profileCompleted,
    );
    await prefs.setBool(profileCompletedKey(effectiveUid), profileCompleted);

    // Also persist a cohesive per-user JSON snapshot for instant offline pre-fill.
    final snapshot = <String, dynamic>{
      'date_of_birth': dateOfBirth ?? prefs.getString(dobKey),
      'biological_sex': biologicalSex ?? prefs.getString(sexKey),
      'blood_group': bloodGroup ?? prefs.getString(bgKey),
      'phone_number': phoneNumber ?? prefs.getString(phoneKey),
      'drug_allergies':
          resolvedAllergies ?? _decodeStringList(prefs.getString(allergyKey)),
      'health_conditions':
          resolvedConditions ?? _decodeStringList(prefs.getString(condKey)),
      'morning_dose_time': morningDoseTime,
      'afternoon_dose_time': afternoonDoseTime,
      'evening_dose_time': eveningDoseTime,
      'night_dose_time': nightDoseTime,
      'profile_completed': profileCompleted,
    };
    await prefs.setString(profileCacheKey(effectiveUid), jsonEncode(snapshot));
  }

  /// Offline-first `PUT /users/profile` update. Never throws so UI isn't blocked.
  static Future<Map<String, dynamic>?> saveUserProfile(
    Map<String, dynamic> payload,
  ) async {
    try {
      final resp = await _authorizedRequest(
        method: 'PUT',
        url: ApiConstants.usersProfileEndpoint,
        jsonBody: payload,
      );
      if (resp != null && resp.statusCode == 200) {
        final decoded = jsonDecode(resp.body);
        if (decoded is Map<String, dynamic>) {
          final uid = decoded['uid']?.toString() ?? currentUidOrNull;
          final bool completed = decoded['profile_completed'] == true;
          final List<String>? allergies = payload.containsKey('drug_allergies')
              ? ((decoded['drug_allergies'] is List)
                  ? (decoded['drug_allergies'] as List)
                      .map((e) => e.toString())
                      .toList()
                  : <String>[])
              : null;
          final List<String>? conditions =
              payload.containsKey('health_conditions')
                  ? ((decoded['health_conditions'] is List)
                      ? (decoded['health_conditions'] as List)
                          .map((e) => e.toString())
                          .toList()
                      : <String>[])
                  : null;
          await saveLocalProfile(
            uid: uid,
            dateOfBirth: decoded['date_of_birth']?.toString(),
            biologicalSex: decoded['biological_sex']?.toString(),
            bloodGroup: decoded['blood_group']?.toString(),
            phoneNumber: decoded['phone_number']?.toString(),
            drugAllergies: allergies,
            healthConditions: conditions,
            morningDoseTime:
                decoded['morning_dose_time']?.toString() ?? '08:00',
            afternoonDoseTime:
                decoded['afternoon_dose_time']?.toString() ?? '13:30',
            eveningDoseTime:
                decoded['evening_dose_time']?.toString() ?? '18:00',
            nightDoseTime: decoded['night_dose_time']?.toString() ?? '21:00',
            profileCompleted: completed,
          );
          return decoded;
        }
      } else if (resp != null) {
        debugPrint('[Sync] PUT /users/profile returned HTTP ${resp.statusCode}');
      }
    } catch (e) {
      debugPrint('[Sync] saveUserProfile skipped (offline/error): $e');
    }
    return null;
  }

  /// Best-effort `GET /users/me` fetch. Caches `profile_completed` locally if true.
  static Future<Map<String, dynamic>?> fetchUserProfile() async {
    try {
      final resp = await _authorizedRequest(
        method: 'GET',
        url: ApiConstants.usersMeEndpoint,
      );
      if (resp != null && resp.statusCode == 200) {
        final decoded = jsonDecode(resp.body);
        if (decoded is Map<String, dynamic>) {
          final bool completed = decoded['profile_completed'] == true;
          final List<String> allergies = (decoded['drug_allergies'] is List)
              ? (decoded['drug_allergies'] as List)
                  .map((e) => e.toString())
                  .toList()
              : [];
          final List<String> conditions = (decoded['health_conditions'] is List)
              ? (decoded['health_conditions'] as List)
                  .map((e) => e.toString())
                  .toList()
              : [];
          await saveLocalProfile(
            uid: decoded['uid']?.toString() ?? currentUidOrNull,
            dateOfBirth: decoded['date_of_birth']?.toString(),
            biologicalSex: decoded['biological_sex']?.toString(),
            bloodGroup: decoded['blood_group']?.toString(),
            phoneNumber: decoded['phone_number']?.toString(),
            drugAllergies: allergies,
            healthConditions: conditions,
            morningDoseTime:
                decoded['morning_dose_time']?.toString() ?? '08:00',
            afternoonDoseTime:
                decoded['afternoon_dose_time']?.toString() ?? '13:30',
            eveningDoseTime:
                decoded['evening_dose_time']?.toString() ?? '18:00',
            nightDoseTime: decoded['night_dose_time']?.toString() ?? '21:00',
            profileCompleted: completed,
            preserveExistingWhenEmpty: true,
          );
          return decoded;
        }
      }
    } catch (e) {
      debugPrint('[Sync] fetchUserProfile skipped (offline/error): $e');
    }
    return null;
  }

  /// Lightweight unauthenticated check (`POST /auth/check-email`) used by
  /// LoginScreen to distinguish non-existent emails, wrong passwords, and
  /// Google-only accounts when Firebase Email Enumeration Protection is active.
  /// Returns `null` if offline or the backend is unreachable.
  static Future<Map<String, dynamic>?> checkEmailStatus(String email) async {
    final cleaned = email.trim().toLowerCase();
    if (cleaned.isEmpty || !cleaned.contains('@')) return null;
    try {
      final resp = await http
          .post(
            Uri.parse(ApiConstants.authCheckEmailEndpoint),
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({'email': cleaned}),
          )
          .timeout(const Duration(seconds: 4));
      if (resp.statusCode == 200) {
        final decoded = jsonDecode(resp.body);
        if (decoded is Map<String, dynamic>) {
          return decoded;
        }
      }
    } catch (e) {
      debugPrint('[Auth] checkEmailStatus skipped: $e');
    }
    return null;
  }

  /// Offline-first, best-effort sync of the authenticated user's profile to `users`.
  /// Never throws so login or app startup is never blocked by cold starts or offline mode.
  static Future<void> syncUserProfile({String? fullNameOverride}) async {
    try {
      final user = FirebaseAuth.instance.currentUser;
      if (user == null) return;

      final String? providerId = user.providerData.isNotEmpty
          ? user.providerData.first.providerId
          : null;
      final String? fullName =
          (fullNameOverride != null && fullNameOverride.trim().isNotEmpty)
              ? fullNameOverride.trim()
              : (user.displayName?.trim().isNotEmpty == true
                  ? user.displayName!.trim()
                  : null);

      final resp = await _authorizedRequest(
        method: 'POST',
        url: ApiConstants.usersSyncEndpoint,
        jsonBody: {
          'email': user.email,
          'full_name': fullName,
          'auth_provider': providerId,
          'photo_url': user.photoURL,
        },
      );
      if (resp != null && resp.statusCode != 200) {
        debugPrint('[Sync] User profile sync returned HTTP ${resp.statusCode}');
      }
    } catch (e) {
      debugPrint('[Sync] User profile sync skipped (offline/error): $e');
    }
  }

  /// Offline-first, queued, non-blocking cloud sync for medications and dose logs.
  static Future<SyncResult> syncAll() => _executeWithQueue(_performSync);

  static Future<SyncResult> _performSync() async {
    User? user;
    try {
      user = FirebaseAuth.instance.currentUser;
    } catch (_) {
      statusNotifier.value = SyncState.idle;
      return const SyncResult(
        success: false,
        message: 'Firebase not initialized.',
      );
    }
    if (user == null) {
      statusNotifier.value = SyncState.idle;
      return const SyncResult(
        success: false,
        message: 'Sign in to sync with cloud.',
      );
    }

    statusNotifier.value = SyncState.syncing;
    int pushedMeds = 0;
    int pushedLogs = 0;
    int pulledMeds = 0;
    int pulledLogs = 0;
    bool hadNetworkFailure = false;

    try {
      final prefs = await SharedPreferences.getInstance();
      try {
        await prefs.reload();
      } catch (_) {}

      final switchedAccount = await UserStorage.activateUser(
        prefs,
        uid: user.uid,
      );
      if (switchedAccount) {
        try {
          await NotificationService().cancelAllReminders();
        } catch (_) {}
        _wasOffline = false;
      }

      // 0. Best-effort user profile sync + pull fresh profile for this account.
      await syncUserProfile();
      if (switchedAccount) {
        await fetchUserProfile();
      }

      final medsKey = UserStorage.key('saved_medications', uid: user.uid);

      // 1. Ensure all local medications for THIS account have valid UUIDs.
      final rawMedsJson = prefs.getString(medsKey) ?? '[]';
      final decodedMeds = jsonDecode(rawMedsJson);
      final List<dynamic> localMedsRaw = decodedMeds is List ? decodedMeds : [];
      final localMeds = ensureMedicationUuids(localMedsRaw);
      if (localMeds.length == localMedsRaw.length) {
        await prefs.setString(medsKey, jsonEncode(localMeds));
      }

      // 1b. Flush queued offline medication deletions before pulling GET /meds
      // so deleted items are never resurrected as ghost rows during sync.
      final pendingDeletedIds = await _loadPendingDeletedMedIds(prefs);
      if (pendingDeletedIds.isNotEmpty) {
        final flushedIds = <String>{};
        for (final medId in pendingDeletedIds.toList()) {
          final delResp = await _authorizedRequest(
            method: 'DELETE',
            url: '${ApiConstants.medsEndpoint}/$medId',
          );
          if (delResp != null &&
              (delResp.statusCode == 200 || delResp.statusCode == 404)) {
            flushedIds.add(medId);
          } else {
            hadNetworkFailure = true;
          }
        }
        pendingDeletedIds.removeAll(flushedIds);
        await _savePendingDeletedMedIds(prefs, pendingDeletedIds);
      }

      // 2. Push local medications to backend.
      if (localMeds.isNotEmpty) {
        final medPayloads = localMeds.map((m) {
          final norm = NotificationService.normalizeMedication(m);
          return {
            'id': norm['id'],
            'name': norm['name'],
            'dosage': norm['dosage'],
            'schedule_type': norm['schedule_type'],
            'slot_doses': norm['slot_doses'],
            'slot_times': norm['slot_times'],
            'meal_timing': norm['meal_timing'],
            'duration_days': norm['duration_days'],
            'start_date': norm['start_date'],
            'needs_review': (norm['schedule_type'] == 'needs_review' ||
                norm['schedule_type'] == 'unsupported_cadence'),
            'notes': norm['warning_note'],
          };
        }).toList();

        final pushMedsResp = await _authorizedRequest(
          method: 'POST',
          url: ApiConstants.medsSyncEndpoint,
          jsonBody: medPayloads,
        );
        if (pushMedsResp != null && pushMedsResp.statusCode == 200) {
          final body = jsonDecode(pushMedsResp.body);
          if (body is Map && body['synced_ids'] is List) {
            pushedMeds = (body['synced_ids'] as List).length;
          }
        } else {
          hadNetworkFailure = true;
          debugPrint('[Sync] Meds push failed: ${pushMedsResp?.statusCode}');
        }
      }

      // 3. Push unsynced dose logs and record confirmed synced_ids.
      final localLogs = await DoseLogService.getDoseLogs();
      final unsyncedLogs = localLogs
          .where((l) => l['synced'] != true)
          .map((l) => {
                'id': l['id'],
                'medication_id': l['medication_id'],
                'scheduled_for': l['scheduled_for'],
                'slot': l['slot'],
                'dose_amount': l['dose_amount'],
                'status': l['status'],
                'logged_at': l['logged_at'],
              })
          .toList();

      final Set<String> confirmedSyncedIds = {};
      if (unsyncedLogs.isNotEmpty) {
        final pushLogsResp = await _authorizedRequest(
          method: 'POST',
          url: ApiConstants.doseLogsSyncEndpoint,
          jsonBody: unsyncedLogs,
        );
        if (pushLogsResp != null && pushLogsResp.statusCode == 200) {
          final body = jsonDecode(pushLogsResp.body);
          if (body is Map && body['synced_ids'] is List) {
            for (final id in body['synced_ids'] as List) {
              confirmedSyncedIds.add(id.toString());
            }
            pushedLogs = confirmedSyncedIds.length;
          }
        } else {
          hadNetworkFailure = true;
          debugPrint(
              '[Sync] Dose logs push failed: ${pushLogsResp?.statusCode}');
        }
      }

      // 3b. Flush queued offline dose log deletions (from Undo) before pulling
      // GET /dose-logs so undone logs are never resurrected.
      final pendingDelLogsKey = UserStorage.key('pending_deleted_dose_log_ids', uid: user.uid);
      final rawDelLogs = prefs.getString(pendingDelLogsKey) ?? '[]';
      final Set<String> pendingDelLogIds = {};
      try {
        final parsed = jsonDecode(rawDelLogs);
        if (parsed is List) {
          for (final id in parsed) {
            pendingDelLogIds.add(id.toString());
          }
        }
      } catch (_) {}
      if (pendingDelLogIds.isNotEmpty) {
        final flushedLogIds = <String>{};
        for (final logId in pendingDelLogIds.toList()) {
          final delResp = await _authorizedRequest(
            method: 'DELETE',
            url: '${ApiConstants.doseLogsEndpoint}/$logId',
          );
          if (delResp != null &&
              (delResp.statusCode == 200 || delResp.statusCode == 404)) {
            flushedLogIds.add(logId);
          } else {
            hadNetworkFailure = true;
          }
        }
        pendingDelLogIds.removeAll(flushedLogIds);
        await prefs.setString(
          pendingDelLogsKey,
          jsonEncode(pendingDelLogIds.toList()),
        );
      }

      // 4. Pull & merge cloud medications.
      List<dynamic> cloudMeds = [];
      final getMedsResp = await _authorizedRequest(
        method: 'GET',
        url: ApiConstants.medsEndpoint,
      );
      if (getMedsResp != null && getMedsResp.statusCode == 200) {
        final body = jsonDecode(getMedsResp.body);
        if (body is Map && body['medications'] is List) {
          cloudMeds = body['medications'] as List;
          pulledMeds = cloudMeds.length;
        }
      } else {
        hadNetworkFailure = true;
      }

      final filteredCloudMeds =
          filterDeletedMedicationIds(cloudMeds, pendingDeletedIds);
      final int previousMedCount = localMeds.length;
      final mergedMeds = mergeMedications(localMeds, filteredCloudMeds);
      await prefs.setString(medsKey, jsonEncode(mergedMeds));

      if (switchedAccount || mergedMeds.length > previousMedCount) {
        try {
          await NotificationService().cancelAllReminders();
          await NotificationService().scheduleMedicationReminders(mergedMeds);
        } catch (e) {
          debugPrint('[Sync] Alarm reschedule after pull failed: $e');
        }
      }

      // 5. Pull & merge cloud dose logs (always reload first for background isolate safety).
      List<dynamic> cloudLogs = [];
      final getLogsResp = await _authorizedRequest(
        method: 'GET',
        url: ApiConstants.doseLogsEndpoint,
      );
      if (getLogsResp != null && getLogsResp.statusCode == 200) {
        final body = jsonDecode(getLogsResp.body);
        if (body is Map && body['dose_logs'] is List) {
          cloudLogs = body['dose_logs'] as List;
          pulledLogs = cloudLogs.length;
        }
      } else {
        hadNetworkFailure = true;
      }

      try {
        await prefs.reload();
      } catch (_) {}
      final latestLocalLogs = await DoseLogService.getDoseLogs();
      final filteredCloudLogs = pendingDelLogIds.isEmpty
          ? cloudLogs
          : cloudLogs
              .where((item) =>
                  item is! Map ||
                  !pendingDelLogIds.contains(item['id']?.toString() ?? ''))
              .toList();
      final mergedLogs = mergeDoseLogs(
        latestLocalLogs,
        filteredCloudLogs,
        confirmedSyncedIds: confirmedSyncedIds,
      );
      await prefs.setString(DoseLogService.storageKey, jsonEncode(mergedLogs));

      if (hadNetworkFailure) {
        _wasOffline = true;
        statusNotifier.value = SyncState.offline;
        return const SyncResult(
          success: false,
          message: 'Offline — changes saved locally.',
        );
      }

      _wasOffline = false;
      statusNotifier.value = SyncState.synced;
      syncCompletedTick.value++;

      debugPrint(
        '[Sync] Done: pushed($pushedMeds meds, $pushedLogs logs), pulled($pulledMeds meds, $pulledLogs logs)',
      );
      return SyncResult(
        success: true,
        pushedMeds: pushedMeds,
        pushedLogs: pushedLogs,
        pulledMeds: pulledMeds,
        pulledLogs: pulledLogs,
        message: 'Synced ($pushedMeds meds, $pushedLogs logs pushed).',
      );
    } catch (e) {
      _wasOffline = true;
      statusNotifier.value = SyncState.offline;
      debugPrint('[Sync] Error during syncAll: $e');
      return const SyncResult(
        success: false,
        message: 'Offline — changes saved locally.',
      );
    }
  }

  /// Best-effort remote deletion when removing a medication locally.
  /// Records a local tombstone first so an offline delete is never resurrected
  /// by the next `GET /meds` sync before the server confirms deletion.
  static Future<void> deleteMedicationRemote(String medId) async {
    final trimmed = medId.trim();
    if (trimmed.isEmpty) return;

    final prefs = await SharedPreferences.getInstance();
    final pendingDeletedIds = await _loadPendingDeletedMedIds(prefs);
    pendingDeletedIds.add(trimmed);
    await _savePendingDeletedMedIds(prefs, pendingDeletedIds);

    try {
      final resp = await _authorizedRequest(
        method: 'DELETE',
        url: '${ApiConstants.medsEndpoint}/$trimmed',
      );
      if (resp != null && (resp.statusCode == 200 || resp.statusCode == 404)) {
        pendingDeletedIds.remove(trimmed);
        await _savePendingDeletedMedIds(prefs, pendingDeletedIds);
      } else if (resp != null) {
        debugPrint(
            '[Sync] Remote delete failed for $trimmed: HTTP ${resp.statusCode}');
      }
    } catch (e) {
      debugPrint('[Sync] Remote delete error for $trimmed: $e');
    }
  }

  /// Permanently cascade-deletes all server-side data for the authenticated user
  /// via `DELETE /user`. Call ONLY after Firebase re-authentication succeeds.
  static Future<void> deleteAccountOnServer() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      throw Exception('You must be signed in to delete your account.');
    }

    final resp = await _authorizedRequest(
      method: 'DELETE',
      url: ApiConstants.userAccountEndpoint,
    );
    if (resp == null) {
      throw Exception('Could not authenticate request. Please sign in again.');
    }
    if (resp.statusCode != 200 && resp.statusCode != 204) {
      String detail = 'HTTP ${resp.statusCode}';
      try {
        final decoded = jsonDecode(resp.body);
        if (decoded is Map && decoded['detail'] != null) {
          detail = decoded['detail'].toString();
        }
      } catch (_) {}
      throw Exception('Account deletion failed: $detail');
    }
  }

  /// Cancels local reminders and wipes scoped `UserStorage` data for [uid]
  /// while preserving device-level theme preference (`is_dark_mode`).
  static Future<void> clearLocalAccountDataForDeletion(String uid) async {
    try {
      await NotificationService().cancelAllReminders();
    } catch (e) {
      debugPrint('[DeleteAccount] Failed to cancel local alarms: $e');
    }
    final prefs = await SharedPreferences.getInstance();
    await UserStorage.clearUserData(prefs, uid: uid);
    await UserStorage.clearActiveSession(prefs);
    resetInMemoryState();
  }

  /// Permanently deletes all user medications and dose logs from cloud AND device.
  static Future<void> deleteAllUserData() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      throw Exception('You must be signed in to delete your cloud data.');
    }

    final resp = await _authorizedRequest(
      method: 'DELETE',
      url: ApiConstants.userDataEndpoint,
    );
    if (resp == null) {
      throw Exception('Could not authenticate request. Please sign in again.');
    }
    if (resp.statusCode != 200) {
      String detail = 'HTTP ${resp.statusCode}';
      try {
        final decoded = jsonDecode(resp.body);
        if (decoded is Map && decoded['detail'] != null) {
          detail = decoded['detail'].toString();
        }
      } catch (_) {}
      throw Exception('Cloud deletion failed: $detail');
    }

    try {
      await NotificationService().cancelAllReminders();
    } catch (e) {
      debugPrint('[DeleteMyData] Failed to cancel local alarms: $e');
    }

    final prefs = await SharedPreferences.getInstance();
    await UserStorage.clearUserData(prefs, uid: user.uid);
    resetInMemoryState();
  }

  /// Resets transient in-memory sync status on sign-out / account switch.
  static void resetInMemoryState() {
    _wasOffline = false;
    _syncPending = false;
    _lastAuthorizedUid = null;
    _forceNextTokenRefresh = true;
    statusNotifier.value = SyncState.idle;
    DoseLogService.changesTick.value++;
    syncCompletedTick.value++;
  }
}
