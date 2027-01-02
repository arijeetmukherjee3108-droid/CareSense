import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Central per-account `SharedPreferences` namespacing & account-switch helper.
///
/// Every user-owned key is stored strictly under `u_<uid>_<baseKey>`.
/// Legacy unscoped keys are never auto-migrated or read as fallbacks so a
/// newly signed-in account always starts 100% empty.
///
/// Truly app-wide preferences (such as `is_dark_mode` and `custom_backend_url`)
/// stay global.
class UserStorage {
  static const String activeUserUidKey = 'active_user_uid';

  static const List<String> userScopedBaseKeys = [
    'saved_medications',
    'pending_deleted_med_ids',
    'pending_deleted_dose_log_ids',
    'dose_logs',
    'screening_history',
    'saved_prescriptions',
    'profile_completed',
    'profile_cache',
    'user_dob',
    'user_sex',
    'user_blood_group',
    'user_phone',
    'user_drug_allergies',
    'user_health_conditions',
    'user_prior_disease',
    'user_medical_reports',
    'morning_dose_time',
    'afternoon_dose_time',
    'evening_dose_time',
    'night_dose_time',
    'medication_reminders_enabled',
    'miui_battery_tip_dismissed',
    'is_onboarded',
  ];

  /// Optional test seam to simulate account switches without Firebase init.
  @visibleForTesting
  static String? debugUidOverride;

  /// Fired whenever a user signs out or switches accounts so mounted screens
  /// clear in-memory caches, lists, and chat messages immediately.
  static final ValueNotifier<int> accountChangedTick = ValueNotifier<int>(0);

  /// Current Firebase UID (or [debugUidOverride]), or `null` if unavailable.
  static String? get currentUidOrNull {
    final override = debugUidOverride?.trim();
    if (override != null && override.isNotEmpty) return override;
    try {
      final uid = FirebaseAuth.instance.currentUser?.uid.trim();
      if (uid != null && uid.isNotEmpty) return uid;
    } catch (_) {}
    return null;
  }

  /// Resolves the storage namespace UID (`uid` -> Firebase UID -> `'local'`).
  static String resolveUid({String? uid}) {
    final explicit = uid?.trim();
    if (explicit != null && explicit.isNotEmpty) return explicit;
    return currentUidOrNull ?? 'local';
  }

  /// Returns the namespaced `SharedPreferences` key: `u_<uid>_<baseKey>`.
  static String key(String baseKey, {String? uid}) {
    final resolved = resolveUid(uid: uid);
    return 'u_${resolved}_$baseKey';
  }

  /// Prefix matching every namespaced key owned by [uid].
  static String prefix({String? uid}) => 'u_${resolveUid(uid: uid)}_';

  /// Removes ONLY [uid]'s namespaced data (`u_<uid>_*`) and walkthrough flags
  /// (`walkthrough_enabled_<uid>`, `walkthrough_seen_<uid>_*`).
  ///
  /// Never calls `prefs.clear()` and never touches other accounts or global
  /// preferences like `is_dark_mode`.
  static Future<void> clearUserData(
    SharedPreferences prefs, {
    String? uid,
  }) async {
    final resolved = resolveUid(uid: uid);
    final userPrefix = 'u_${resolved}_';
    final wkEnabledKey = 'walkthrough_enabled_$resolved';
    final wkSeenPrefix = 'walkthrough_seen_${resolved}_';

    for (final k in prefs.getKeys().toList()) {
      if (k.startsWith(userPrefix) ||
          k == wkEnabledKey ||
          k.startsWith(wkSeenPrefix)) {
        await prefs.remove(k);
      }
    }
  }

  /// Records [uid] as the active signed-in account and notifies open listeners
  /// when switching accounts. Returns `true` if the active account changed from
  /// a different UID.
  static Future<bool> activateUser(
    SharedPreferences prefs, {
    required String uid,
  }) async {
    final trimmed = uid.trim();
    if (trimmed.isEmpty) return false;
    final previous = prefs.getString(activeUserUidKey);
    final switched =
        previous != null && previous.isNotEmpty && previous != trimmed;

    await prefs.setString(activeUserUidKey, trimmed);
    await prefs.setBool('is_logged_in', true);

    if (switched) {
      accountChangedTick.value++;
    }
    return switched;
  }

  /// Clears active-session metadata without erasing per-user namespaced history
  /// so signing back into the same account restores its isolated local data.
  static Future<void> clearActiveSession(SharedPreferences prefs) async {
    await prefs.setBool('is_logged_in', false);
    await prefs.remove(activeUserUidKey);
    accountChangedTick.value++;
  }
}
