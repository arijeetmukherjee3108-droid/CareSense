import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' show PathMetric;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:frontend/core/api_constants.dart';
import 'package:frontend/core/home_palette.dart';
import 'package:frontend/core/user_storage.dart';
import 'package:frontend/services/medication_safety_checker.dart';
import 'package:frontend/services/notification_service.dart';
import 'package:frontend/services/sync_service.dart';
import 'package:frontend/widgets/app_walkthrough_overlay.dart';
import 'package:frontend/widgets/care_sense_toast.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

String _generateUuidV4() {
  final rng = Random.secure();
  final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

class _EditableMedication {
  final String id;
  final TextEditingController nameController;
  final TextEditingController dosageController;
  final TextEditingController durationController;
  final Map<String, bool> selectedSlots;
  final Map<String, TextEditingController> slotDoseControllers;
  final Map<String, String> slotTimes;
  String? frequencyRaw;
  String scheduleType; // daily | as_needed | unsupported_cadence | needs_review
  String mealTiming; // before_meal | after_meal | with_meal | any
  final Set<String> unclearFields;
  String? warningNote;
  bool isCustomDuration;
  String? acknowledgedConflictKey;

  static const List<int> presetDurations = [3, 5, 7, 14];

  bool isConflictAcknowledged(List<MedicationSafetyAlert> alerts) {
    if (alerts.isEmpty || acknowledgedConflictKey == null) return false;
    return acknowledgedConflictKey ==
        MedicationSafetyChecker.buildAckKey(nameController.text, alerts);
  }

  _EditableMedication({
    required this.id,
    required String name,
    required String dosage,
    required int? durationDays,
    required this.selectedSlots,
    required this.slotDoseControllers,
    required this.slotTimes,
    this.frequencyRaw,
    required this.scheduleType,
    this.mealTiming = 'any',
    required this.unclearFields,
    this.warningNote,
    bool? isCustomDuration,
  })  : nameController = TextEditingController(text: name),
        dosageController = TextEditingController(text: dosage),
        durationController = TextEditingController(
          text: (durationDays != null && durationDays > 0)
              ? durationDays.toString()
              : '',
        ),
        isCustomDuration = isCustomDuration ??
            (durationDays != null &&
                durationDays > 0 &&
                !presetDurations.contains(durationDays));

  factory _EditableMedication.fromJson(Map<String, dynamic> rawJson) {
    final json = NotificationService.normalizeMedication(rawJson);
    final String scheduleType =
        (json['schedule_type'] ?? 'needs_review').toString();
    final Map<String, String> slotTimes = Map<String, String>.from(
      NotificationService.defaultSlotTimes,
    );
    if (json['slot_times'] is Map) {
      (json['slot_times'] as Map).forEach((k, v) {
        final key = k.toString();
        if (NotificationService.validSlots.contains(key)) {
          slotTimes[key] = v.toString();
        }
      });
    }

    final Map<String, bool> selectedSlots = {
      for (final s in NotificationService.validSlots) s: false,
    };
    final Map<String, TextEditingController> slotDoseControllers = {
      for (final s in NotificationService.validSlots)
        s: TextEditingController(text: '1'),
    };

    if (scheduleType == 'daily' && json['slot_doses'] is Map) {
      (json['slot_doses'] as Map).forEach((k, v) {
        final key = k.toString();
        if (NotificationService.validSlots.contains(key)) {
          selectedSlots[key] = true;
          slotDoseControllers[key]!.text = v.toString();
        }
      });
    }

    final Set<String> unclear = {};
    if (json['unclear_fields'] is List) {
      for (final f in json['unclear_fields'] as List) {
        unclear.add(f.toString());
      }
    }

    final String id = (rawJson['id'] ?? '').toString().isNotEmpty
        ? rawJson['id'].toString()
        : _generateUuidV4();

    return _EditableMedication(
      id: id,
      name: (json['name'] ?? '').toString(),
      dosage: (json['dosage'] ?? '').toString(),
      durationDays:
          NotificationService.parseNullableDurationDays(json['duration_days']),
      selectedSlots: selectedSlots,
      slotDoseControllers: slotDoseControllers,
      slotTimes: slotTimes,
      frequencyRaw: json['frequency_raw']?.toString(),
      scheduleType: scheduleType,
      mealTiming: (json['meal_timing'] ?? 'any').toString(),
      unclearFields: unclear,
      warningNote: json['warning_note']?.toString(),
    );
  }

  bool get isAsNeeded => scheduleType == 'as_needed';

  bool get hasAnySelectedSlot =>
      NotificationService.validSlots.any((s) => selectedSlots[s] == true);

  Map<String, dynamic> toJson(String startDateIso, String startDateYmd) {
    final String finalScheduleType;
    final Map<String, String> slotDoses = {};

    if (isAsNeeded) {
      finalScheduleType = 'as_needed';
    } else {
      for (final slot in NotificationService.validSlots) {
        if (selectedSlots[slot] == true) {
          final doseText = slotDoseControllers[slot]!.text.trim();
          slotDoses[slot] = doseText.isNotEmpty ? doseText : '1';
        }
      }
      finalScheduleType = slotDoses.isNotEmpty ? 'daily' : 'needs_review';
    }

    final int? durationDays = isAsNeeded
        ? null
        : NotificationService.parseNullableDurationDays(
            durationController.text.trim(),
          );

    final String dosageText = dosageController.text.trim();
    final List<String> remainingUnclear = [];
    if (dosageText.isEmpty) remainingUnclear.add('dosage');
    if (finalScheduleType == 'needs_review') remainingUnclear.add('schedule');
    if (finalScheduleType == 'daily' && durationDays == null) {
      remainingUnclear.add('duration_days');
    }

    final String timeSummary = finalScheduleType == 'daily'
        ? slotDoses.keys
            .map((s) => slotTimes[s] ?? NotificationService.defaultSlotTimes[s]!)
            .join(', ')
        : (finalScheduleType == 'as_needed' ? 'As Needed (SOS)' : 'Needs review');

    return {
      'id': id,
      'name': nameController.text.trim(),
      'dosage': dosageText.isNotEmpty ? dosageText : null,
      'frequency_raw': frequencyRaw,
      'frequency': finalScheduleType == 'as_needed'
          ? 'SOS (As Needed)'
          : slotDoses.entries
              .map(
                (e) =>
                    '${NotificationService.formatSlotLabel(e.key)}: ${e.value}',
              )
              .join(', '),
      'schedule_type': finalScheduleType,
      'slot_doses': slotDoses,
      'slot_times': slotTimes,
      'meal_timing': mealTiming,
      'time': timeSummary,
      'reminderEnabled': finalScheduleType == 'daily' && slotDoses.isNotEmpty,
      'duration_days': durationDays,
      'start_date': startDateYmd,
      'unclear_fields': remainingUnclear,
      'warning_note': null,
      'is_active': true,
      'updated_at': startDateIso,
    };
  }

  void dispose() {
    nameController.dispose();
    dosageController.dispose();
    durationController.dispose();
    for (final c in slotDoseControllers.values) {
      c.dispose();
    }
  }
}

class PrescriptionScreen extends StatefulWidget {
  final File? initialImage;

  const PrescriptionScreen({super.key, this.initialImage});

  @override
  State<PrescriptionScreen> createState() => _PrescriptionScreenState();
}

class _PrescriptionScreenState extends State<PrescriptionScreen> {
  static const Color _reviewAmber = Color(0xFF9A6316);
  static const Color _flagBorderAmber = Color(0xFFC68A2B);

  // Neutral Obsidian Dark Mode palette tokens
  static const Color _dkCanvas = Color(0xFF121215);
  static const Color _dkSurface = Color(0xFF1C1D22);
  static const Color _dkCardSurface = Color(0xFF1A1B21);
  static const Color _dkRecessed = Color(0xFF131419);
  static const Color _dkInput = Color(0xFF16171C);
  static const Color _dkBorder = Color(0xFF262832);
  static const Color _dkInputBorder = Color(0xFF2B2D38);
  static const Color _dkFocusedBorder = Color(0xFF5A5E70);
  static const Color _dkBtnBorder = Color(0xFF333645);
  static const Color _dkDivider = Color(0xFF23252F);
  static const Color _dkDash = Color(0xFF363947);
  static const Color _dkText = Color(0xFFF4F5F8);
  static const Color _dkTextBright = Color(0xFFFFFFFF);
  static const Color _dkTextChip = Color(0xFFF2F3F7);
  static const Color _dkTextSecondary = Color(0xFF9A9CA8);
  static const Color _dkTextMuted = Color(0xFF9A9CA8);
  static const Color _dkLabel = Color(0xFFA8AAB8);
  static const Color _dkTileUnselected = Color(0xFFB4B6C4);
  static const Color _dkTileTimeUnselected = Color(0xFF9496A4);
  static const Color _dkDisabledBg = Color(0xFF1B1C22);
  static const Color _dkDisabledBorder = Color(0xFF272933);
  static const Color _dkDisabledFg = Color(0xFF686B78);
  static const Color _dkStatusAmber = Color(0xFFE5A038);
  static const Color _dkStatusAmberBg = Color(0x1AE5A038);
  static const Color _dkEmerald = Color(0xFF2EB872);
  static const Color _dkAmber = Color(0xFFF5B041);
  static const Color _dkAmberBg = Color(0xFF2B2114);
  static const Color _dkAmberBorder = Color(0x59D98218);
  static const Color _dkDanger = Color(0xFFF06464);
  static const Color _dkDangerBg = Color(0xFF2A191C);
  static const Color _dkDangerBorder = Color(0x59E0525E);

  static const LinearGradient _dkCtaGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [Color(0xFF1E844E), Color(0xFF16693D)],
  );

  final HomePalette _light = HomePalette.sageWellness;
  final ImagePicker _picker = ImagePicker();
  final List<_EditableMedication> _draftMeds = [];

  File? _image;
  bool _isLoading = false;
  bool _isSaving = false;
  bool _didAttemptSave = false;
  String? _errorMessage;
  String? _validationError;
  List<String> _userAllergies = const [];
  List<String> _userConditions = const [];
  Map<String, String> _savedDefaultSlotTimes =
      Map<String, String>.from(NotificationService.defaultSlotTimes);

  // Contextual first-visit walkthrough keys & controller.
  final GlobalKey _wkUploadKey = GlobalKey();
  final GlobalKey _wkReviewHeaderKey = GlobalKey();
  final GlobalKey _wkSaveKey = GlobalKey();
  late final AppWalkthroughController _walkthroughController;

  @override
  void initState() {
    super.initState();
    _image = widget.initialImage;
    _walkthroughController = AppWalkthroughController(
      contextProvider: () => context,
    );
    _loadDefaultSlotTimes();
    _loadHealthProfile();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _maybeStartPageWalkthrough();
    });
  }

  Future<void> _maybeStartPageWalkthrough() async {
    final userId = await WalkthroughService.currentUserId();
    final shouldShow = await WalkthroughService.shouldShowForTab(
      'prescription',
      userId: userId,
    );
    if (!shouldShow || !mounted) return;
    await Future<void>.delayed(const Duration(milliseconds: 220));
    if (!mounted) return;
    await _walkthroughController.startTabTour(
      userId: userId,
      tabKey: 'prescription',
      tabLabel: 'Scan Rx',
      steps: [
        WalkthroughStep(
          targetKey: _wkUploadKey,
          title: 'Scan a Prescription',
          description:
              'Upload or snap a clear photo of your prescription, then tap Extract Medications to pull medicines and timings automatically.',
          borderRadius: 18,
        ),
        WalkthroughStep(
          candidateKeys: [_wkSaveKey, _wkReviewHeaderKey],
          title: 'Review or Add Manually',
          description:
              'Double-check extracted doses here, or tap + Add to enter a medicine yourself. Nothing is added to your schedule until you save.',
          borderRadius: 16,
        ),
      ],
    );
  }

  Future<void> _loadHealthProfile() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      try {
        await prefs.reload();
      } catch (_) {}
      final profile = await SyncService.loadLocalProfile();
      final rawAllergies = profile['drug_allergies'];
      final rawConditions = profile['health_conditions'];
      final allergies = rawAllergies is List
          ? rawAllergies
              .map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty && e.toLowerCase() != 'none')
              .toList()
          : <String>[];
      final conditions = rawConditions is List
          ? rawConditions
              .map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty && e.toLowerCase() != 'none')
              .toList()
          : <String>[];
      if (!mounted) return;
      setState(() {
        _userAllergies = allergies;
        _userConditions = conditions;
      });
    } catch (_) {}
  }

  List<MedicationSafetyAlert> _alertsForMed(_EditableMedication med) {
    return MedicationSafetyChecker.check(
      medicineName: med.nameController.text,
      drugAllergies: _userAllergies,
      healthConditions: _userConditions,
    );
  }

  Future<void> _loadDefaultSlotTimes() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final morning = prefs.getString(UserStorage.key('morning_dose_time'));
      final afternoon = prefs.getString(UserStorage.key('afternoon_dose_time'));
      final evening = prefs.getString(UserStorage.key('evening_dose_time'));
      final night = prefs.getString(UserStorage.key('night_dose_time'));
      if (!mounted) return;
      setState(() {
        _savedDefaultSlotTimes = {
          'morning': morning ?? NotificationService.defaultSlotTimes['morning']!,
          'afternoon':
              afternoon ?? NotificationService.defaultSlotTimes['afternoon']!,
          'evening': evening ?? NotificationService.defaultSlotTimes['evening']!,
          'night': night ?? NotificationService.defaultSlotTimes['night']!,
        };
      });
    } catch (_) {}
  }

  @override
  void dispose() {
    _walkthroughController.dispose();
    for (final med in _draftMeds) {
      med.dispose();
    }
    super.dispose();
  }

  void _clearDrafts() {
    for (final med in _draftMeds) {
      med.dispose();
    }
    _draftMeds.clear();
    _validationError = null;
    _didAttemptSave = false;
  }

  String _formatTime12Short(String hhmm) {
    final parts = hhmm.split(':');
    final h = int.tryParse(parts[0]) ?? 8;
    final m = parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0;
    final suffix = h >= 12 ? 'PM' : 'AM';
    final h12 = h % 12 == 0 ? 12 : h % 12;
    return '$h12:${m.toString().padLeft(2, '0')} $suffix';
  }

  Future<void> _pickImage(ImageSource source) async {
    final picked = await _picker.pickImage(source: source);
    if (picked != null) {
      setState(() {
        _image = File(picked.path);
        _errorMessage = null;
        _clearDrafts();
      });
    }
  }

  void _openFullScreenPhoto() {
    final imageFile = _image;
    if (imageFile == null) return;
    HapticFeedback.selectionClick();
    Navigator.of(context).push(
      PageRouteBuilder<void>(
        opaque: true,
        barrierColor: const Color(0xFF0A0A0D),
        transitionDuration: const Duration(milliseconds: 200),
        reverseTransitionDuration: const Duration(milliseconds: 160),
        pageBuilder: (_, _, _) => _FullScreenPhotoViewer(imageFile: imageFile),
        transitionsBuilder: (_, animation, _, child) =>
            FadeTransition(opacity: animation, child: child),
      ),
    );
  }

  void _showImageSourceSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) {
        final isDark = Theme.of(sheetCtx).brightness == Brightness.dark;
        final sheetBg = isDark ? const Color(0xFF18191F) : _light.surface;
        final handleColor = isDark ? const Color(0xFF3A3D4C) : _light.border;
        final titleColor = isDark ? _dkText : _light.inkPrimary;
        final subColor = isDark ? _dkTextSecondary : _light.inkSecondary;

        return Container(
          decoration: BoxDecoration(
            color: sheetBg,
            borderRadius: BorderRadius.vertical(
              top: Radius.circular(isDark ? 24 : 28),
            ),
            border: isDark
                ? const Border(
                    top: BorderSide(color: Color(0xFF272934), width: 1),
                  )
                : null,
          ),
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: handleColor,
                        borderRadius: BorderRadius.circular(99),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Upload prescription',
                    style: TextStyle(
                      color: titleColor,
                      fontSize: 19,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.3,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Use a clear, well-lit photo so medicine names scan accurately.',
                    style: TextStyle(
                      color: subColor,
                      fontSize: 13,
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: 18),
                  Row(
                    children: [
                      Expanded(
                        child: _PressScaleTile(
                          pressedScale: 0.97,
                          onTap: () {
                            HapticFeedback.selectionClick();
                            Navigator.pop(sheetCtx);
                            _pickImage(ImageSource.camera);
                          },
                          child: Container(
                            padding: const EdgeInsets.all(18),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? const Color(0xFF262834)
                                  : _light.inkPrimary,
                              borderRadius: BorderRadius.circular(20),
                              border: isDark
                                  ? Border.all(color: const Color(0xFF3A3E50))
                                  : null,
                              boxShadow: isDark
                                  ? null
                                  : [
                                      BoxShadow(
                                        color: _light.inkPrimary
                                            .withValues(alpha: 0.16),
                                        blurRadius: 14,
                                        offset: const Offset(0, 6),
                                      ),
                                    ],
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Container(
                                  width: 44,
                                  height: 44,
                                  decoration: BoxDecoration(
                                    color: isDark
                                        ? const Color(0xFF1F8A53)
                                        : _light.surface.withValues(alpha: 0.12),
                                    shape: BoxShape.circle,
                                  ),
                                  child: Icon(
                                    Icons.camera_alt_outlined,
                                    color: isDark
                                        ? const Color(0xFFFFFFFF)
                                        : _light.surface,
                                    size: 22,
                                  ),
                                ),
                                const SizedBox(height: 16),
                                Text(
                                  'Take photo',
                                  style: TextStyle(
                                    color: isDark
                                        ? const Color(0xFFFFFFFF)
                                        : _light.surface,
                                    fontSize: 15,
                                    fontWeight: isDark
                                        ? FontWeight.w600
                                        : FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  'Use camera',
                                  style: TextStyle(
                                    color: isDark
                                        ? const Color(0xFFA6A9B8)
                                        : _light.border,
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: _PressScaleTile(
                          pressedScale: 0.97,
                          onTap: () {
                            HapticFeedback.selectionClick();
                            Navigator.pop(sheetCtx);
                            _pickImage(ImageSource.gallery);
                          },
                          child: Container(
                            padding: const EdgeInsets.all(18),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? const Color(0xFF131419)
                                  : _light.accentSoft,
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(
                                color: isDark
                                    ? const Color(0xFF262833)
                                    : _light.border,
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Container(
                                  width: 44,
                                  height: 44,
                                  decoration: BoxDecoration(
                                    color: isDark
                                        ? const Color(0xFF22242E)
                                        : _light.surface,
                                    shape: BoxShape.circle,
                                    border: isDark
                                        ? null
                                        : Border.all(color: _light.border),
                                  ),
                                  child: Icon(
                                    Icons.photo_library_outlined,
                                    color: isDark
                                        ? const Color(0xFFD8DAE3)
                                        : _light.accentDeep,
                                    size: 22,
                                  ),
                                ),
                                const SizedBox(height: 16),
                                Text(
                                  'Gallery',
                                  style: TextStyle(
                                    color: isDark
                                        ? const Color(0xFFECEEF4)
                                        : _light.inkPrimary,
                                    fontSize: 15,
                                    fontWeight: isDark
                                        ? FontWeight.w600
                                        : FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  'Pick from photos',
                                  style: TextStyle(
                                    color: isDark
                                        ? const Color(0xFF8C8F9E)
                                        : _light.inkSecondary,
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  String _extractErrorDetail(String responseBody, int statusCode) {
    try {
      final decoded = jsonDecode(responseBody);
      if (decoded is Map && decoded['detail'] != null) {
        return decoded['detail'].toString();
      }
    } catch (_) {}
    return 'Could not extract medications (HTTP $statusCode).';
  }

  Future<void> _analyzePrescription() async {
    if (_image == null) return;

    setState(() {
      _isLoading = true;
      _errorMessage = null;
      _clearDrafts();
    });

    try {
      final uri = Uri.parse(ApiConstants.extractMedsEndpoint);

      final request = http.MultipartRequest('POST', uri)
        ..headers['X-Pinggy-No-Screen'] = 'true'
        ..headers['User-Agent'] = 'CareSenseApp/1.0'
        ..files.add(await http.MultipartFile.fromPath('file', _image!.path));

      final response = await request.send().timeout(ApiConstants.mlTimeout);
      final respStr =
          await response.stream.bytesToString().timeout(ApiConstants.mlTimeout);

      if (response.statusCode == 200) {
        final data = jsonDecode(respStr);
        final rawMeds = data['medicines'];
        if (rawMeds is! List || rawMeds.isEmpty) {
          setState(() {
            _errorMessage =
                'No medications were detected. Please upload a clearer photo or add them manually.';
          });
          return;
        }

        // Hold extracted items in draft state for explicit user review before saving.
        setState(() {
          for (final item in rawMeds) {
            if (item is Map) {
              _draftMeds.add(
                _EditableMedication.fromJson(Map<String, dynamic>.from(item)),
              );
            }
          }
        });
      } else {
        final detail = _extractErrorDetail(respStr, response.statusCode);
        setState(() => _errorMessage = detail);
        if (mounted) {
          showCareSenseToast(context, detail, isError: true);
        }
      }
    } catch (e) {
      debugPrint('Prescription scan network error: $e');
      final sanitized = sanitizeToastMessage(e.toString());
      final msg = sanitized == e.toString()
          ? 'Could not scan prescription. Please try again.'
          : sanitized;
      setState(() => _errorMessage = msg);
      if (mounted) {
        CareSenseToast.show(context, msg, isError: true);
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _addManualMedication() {
    setState(() {
      _validationError = null;
      _draftMeds.add(
        _EditableMedication(
          id: _generateUuidV4(),
          name: '',
          dosage: '',
          durationDays: null,
          selectedSlots: {
            for (final s in NotificationService.validSlots) s: false,
          },
          slotDoseControllers: {
            for (final s in NotificationService.validSlots)
              s: TextEditingController(text: '1'),
          },
          slotTimes: Map<String, String>.from(_savedDefaultSlotTimes),
          scheduleType: 'needs_review',
          mealTiming: 'any',
          unclearFields: {},
          warningNote: null,
        ),
      );
    });
  }

  void _removeMedication(int index) {
    setState(() {
      _validationError = null;
      _draftMeds[index].dispose();
      _draftMeds.removeAt(index);
    });
  }

  Future<void> _confirmAndSave() async {
    if (_draftMeds.isEmpty) return;
    setState(() => _didAttemptSave = true);

    for (int i = 0; i < _draftMeds.length; i++) {
      final med = _draftMeds[i];
      final medName = med.nameController.text.trim();
      if (medName.isEmpty) {
        setState(() {
          _validationError =
              'Medication ${i + 1} is missing a name. Enter a name before saving.';
        });
        return;
      }
      if (!med.isAsNeeded && !med.hasAnySelectedSlot) {
        setState(() {
          _validationError =
              '"$medName" needs a schedule: pick at least one slot or turn on As needed (SOS).';
        });
        return;
      }
    }

    // Save-time gate: require explicit doctor-approval confirmation for any
    // unacknowledged allergy or condition conflict before saving.
    final unacked = <({_EditableMedication med, List<MedicationSafetyAlert> alerts})>[];
    for (final med in _draftMeds) {
      final alerts = _alertsForMed(med);
      if (alerts.isNotEmpty && !med.isConflictAcknowledged(alerts)) {
        unacked.add((med: med, alerts: alerts));
      }
    }
    if (unacked.isNotEmpty) {
      final approved = await _showDoctorApprovalDialog(unacked);
      if (approved != true || !mounted) return;
      setState(() {
        for (final entry in unacked) {
          entry.med.acknowledgedConflictKey =
              MedicationSafetyChecker.buildAckKey(
            entry.med.nameController.text,
            entry.alerts,
          );
        }
      });
    }

    setState(() {
      _validationError = null;
      _isSaving = true;
    });

    try {
      final now = DateTime.now();
      final nowIso = now.toUtc().toIso8601String();
      final startDateYmd =
          '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';

      final confirmedMeds =
          _draftMeds.map((m) => m.toJson(nowIso, startDateYmd)).toList();

      final prefs = await SharedPreferences.getInstance();
      final medsKey = UserStorage.key('saved_medications');
      final String existingMedsJson = prefs.getString(medsKey) ?? '[]';
      final List<dynamic> existingMeds = jsonDecode(existingMedsJson);
      existingMeds.addAll(confirmedMeds);
      await prefs.setString(medsKey, jsonEncode(existingMeds));

      String persistedImagePath = '';
      if (_image != null) {
        persistedImagePath = _image!.path;
        try {
          if (_image!.existsSync()) {
            final appDir = await getApplicationDocumentsDirectory();
            final rxDir = Directory('${appDir.path}/prescriptions');
            if (!rxDir.existsSync()) {
              rxDir.createSync(recursive: true);
            }
            final dotIdx = _image!.path.lastIndexOf('.');
            final ext = (dotIdx != -1 && dotIdx > _image!.path.length - 6)
                ? _image!.path.substring(dotIdx)
                : '.jpg';
            final dest = File(
              '${rxDir.path}/rx_${now.millisecondsSinceEpoch}$ext',
            );
            await _image!.copy(dest.path);
            persistedImagePath = dest.path;
          }
        } catch (e) {
          debugPrint('Could not copy prescription image to app dir: $e');
        }
      }

      final rxKey = UserStorage.key('saved_prescriptions');
      final String existingPrescriptionsJson = prefs.getString(rxKey) ?? '[]';
      final List<dynamic> existingPrescriptions =
          jsonDecode(existingPrescriptionsJson);
      existingPrescriptions.add({
        'date': nowIso,
        'imagePath': persistedImagePath,
        'medicines': confirmedMeds,
      });
      await prefs.setString(
        rxKey,
        jsonEncode(existingPrescriptions),
      );
      SyncService.syncCompletedTick.value++;

      try {
        final scheduled =
            await NotificationService().scheduleMedicationReminders(existingMeds);
        if (!scheduled && mounted) {
          CareSenseToast.showBanner(
            context,
            message: 'Notifications paused',
            actionLabel: 'Enable',
            dismissOnAction: false,
            onAction: () => unawaited(() async {
              final ok =
                  await NotificationService().requestOrOpenNotificationSettings();
              if (ok) {
                await NotificationService()
                    .scheduleMedicationReminders(existingMeds, promptIfDenied: false);
                CareSenseToast.dismissBanner();
              }
            }()),
          );
        }
      } catch (e) {
        debugPrint('Notification scheduling failed: $e');
        if (mounted) {
          CareSenseToast.showBanner(
            context,
            message: 'Notifications paused',
            actionLabel: 'Enable',
            dismissOnAction: false,
            onAction: () => unawaited(() async {
              final ok =
                  await NotificationService().requestOrOpenNotificationSettings();
              if (ok) {
                await NotificationService()
                    .scheduleMedicationReminders(existingMeds, promptIfDenied: false);
                CareSenseToast.dismissBanner();
              }
            }()),
          );
        }
      }

      // Fire-and-forget cloud sync
      SyncService.syncAll();

      if (mounted) {
        CareSenseToast.show(
          context,
          confirmedMeds.length > 1 ? 'Saved & reminders set' : 'Medications saved',
          aboveFab: true,
        );
        Navigator.pop(context);
      }
    } catch (e) {
      debugPrint('Failed to save medications: $e');
      if (mounted) {
        final sanitized = sanitizeToastMessage(e.toString());
        final msg = sanitized == e.toString()
            ? 'Could not save medications. Please try again.'
            : sanitized;
        CareSenseToast.show(context, msg, isError: true);
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<bool?> _showDoctorApprovalDialog(
    List<({_EditableMedication med, List<MedicationSafetyAlert> alerts})> flagged,
  ) {
    return showDialog<bool>(
      context: context,
      builder: (dialogCtx) {
        final isDark = Theme.of(dialogCtx).brightness == Brightness.dark;
        final surface = isDark ? _dkSurface : _light.surface;
        final titleColor = isDark ? _dkText : const Color(0xFF1F2B21);
        final subColor = isDark ? _dkTextSecondary : const Color(0xFF58695A);
        final boxBg = isDark ? _dkInput : const Color(0xFFFFFFFF);
        final boxBorder = isDark ? _dkInputBorder : const Color(0xFFD4DAC2);
        final dividerColor = isDark ? _dkDivider : const Color(0xFFECEFD9);
        final iconBg = isDark ? _dkDangerBg : const Color(0xFFF9EAEA);
        final iconColor = isDark ? _dkDanger : const Color(0xFFB84A4A);

        return Dialog(
          backgroundColor: surface,
          elevation: isDark ? 0 : 8,
          insetPadding: const EdgeInsets.symmetric(horizontal: 24),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
            side: isDark
                ? const BorderSide(color: _dkBorder, width: 1)
                : BorderSide.none,
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(22, 24, 22, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: iconBg,
                        shape: BoxShape.circle,
                        border: isDark
                            ? Border.all(color: _dkDangerBorder)
                            : null,
                      ),
                      child: Icon(
                        Icons.warning_amber_rounded,
                        color: iconColor,
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'Doctor approval needed',
                        style: TextStyle(
                          color: titleColor,
                          fontSize: 19,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.3,
                          height: 1.2,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: boxBg,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: boxBorder),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (int i = 0; i < flagged.length; i++) ...[
                        Builder(
                          builder: (_) {
                            final entry = flagged[i];
                            final medName =
                                entry.med.nameController.text.trim();
                            final hasAllergy = entry.alerts.any(
                              (a) => a.severity == SafetyAlertSeverity.allergy,
                            );
                            final conflictNames = entry.alerts
                                .map((a) => a.matchedProfileItem)
                                .toSet()
                                .join(', ');
                            return Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Padding(
                                  padding: const EdgeInsets.only(top: 5),
                                  child: Container(
                                    width: 7,
                                    height: 7,
                                    decoration: BoxDecoration(
                                      color: hasAllergy
                                          ? iconColor
                                          : (isDark
                                              ? _dkAmber
                                              : const Color(0xFFC5831F)),
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        medName,
                                        style: TextStyle(
                                          color: titleColor,
                                          fontSize: 14,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      const SizedBox(height: 1),
                                      Text(
                                        'Conflicts with $conflictNames',
                                        style: TextStyle(
                                          color: subColor,
                                          fontSize: 12.5,
                                          height: 1.3,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            );
                          },
                        ),
                        if (i < flagged.length - 1)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Divider(
                              height: 1,
                              thickness: 1,
                              color: dividerColor,
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  "Has your doctor confirmed that it's safe for you to take this?",
                  style: TextStyle(
                    color: subColor,
                    fontSize: 13.5,
                    height: 1.45,
                  ),
                ),
                const SizedBox(height: 18),
                SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: isDark
                      ? DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: _dkCtaGradient,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Material(
                            color: Colors.transparent,
                            child: InkWell(
                              borderRadius: BorderRadius.circular(14),
                              onTap: () => Navigator.pop(dialogCtx, true),
                              child: const Padding(
                                padding: EdgeInsets.symmetric(horizontal: 12),
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Icon(
                                      Icons.check_rounded,
                                      size: 17,
                                      color: Colors.white,
                                    ),
                                    SizedBox(width: 8),
                                    Flexible(
                                      child: Text(
                                        'Yes, doctor approved',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: Colors.white,
                                          fontSize: 14.5,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        )
                      : ElevatedButton.icon(
                          onPressed: () => Navigator.pop(dialogCtx, true),
                          icon: const Icon(Icons.check_rounded, size: 17),
                          label: const Text(
                            'Yes, doctor approved',
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF1F2B21),
                            foregroundColor: const Color(0xFFFAFBF7),
                            elevation: 0,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                        ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  height: 44,
                  child: TextButton(
                    onPressed: () => Navigator.pop(dialogCtx, false),
                    style: TextButton.styleFrom(
                      backgroundColor:
                          isDark ? _dkInput : const Color(0xFFECEFD9),
                      foregroundColor:
                          isDark ? _dkTextChip : const Color(0xFF1F2B21),
                      side: isDark
                          ? const BorderSide(color: _dkBtnBorder)
                          : null,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    child: const Text(
                      'Review cards',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildSafetyAlertBanner(
    _EditableMedication med,
    List<MedicationSafetyAlert> alerts,
    bool isDark,
  ) {
    if (alerts.isEmpty) return const SizedBox.shrink();

    final primary = alerts.first;
    final bool isAllergy = primary.severity == SafetyAlertSeverity.allergy;
    final bool isAcked = med.isConflictAcknowledged(alerts);

    final Color bg = isDark
        ? (isAllergy ? _dkDangerBg : _dkAmberBg)
        : (isAllergy ? const Color(0xFFFDF3F3) : const Color(0xFFFEF8EC));
    final Color borderColor = isDark
        ? (isAllergy ? _dkDangerBorder : _dkAmberBorder)
        : (isAllergy ? const Color(0xFFECC8C8) : const Color(0xFFEEDBB6));
    final Color stripeColor = isDark
        ? (isAllergy ? _dkDanger : _dkAmber)
        : (isAllergy ? const Color(0xFFB84A4A) : const Color(0xFFC5831F));
    final Color badgeBg = isDark
        ? (isAllergy ? const Color(0xFF3A1E22) : const Color(0xFF3A2C17))
        : (isAllergy ? const Color(0xFFF8DFDF) : const Color(0xFFFBEBC8));
    final Color accentColor = isDark
        ? (isAllergy ? _dkDanger : _dkAmber)
        : (isAllergy ? const Color(0xFFB84A4A) : const Color(0xFF9A6316));
    final Color bodyColor = isDark
        ? (isAllergy ? const Color(0xFFF2CFD3) : const Color(0xFFF0DFC2))
        : (isAllergy ? const Color(0xFF4E2626) : const Color(0xFF5E4114));
    final Color ackBg = isDark ? const Color(0xFF16211B) : const Color(0xFFEFF5EC);
    final Color ackBorder =
        isDark ? const Color(0x592EB872) : const Color(0xFFC8D9C3);
    final Color ackIconBg = isDark ? _dkEmerald : const Color(0xFF4D6B4B);
    final Color ackIconFg = isDark ? _dkCanvas : const Color(0xFFFAFBF7);
    final Color ackTitle = isDark ? _dkText : const Color(0xFF1F2B21);
    final Color ackSub = isDark ? _dkTextSecondary : const Color(0xFF58695A);
    final Color pillBg = isDark ? _dkInput : const Color(0xFFFFFFFF);
    final Color undoBorder = isDark ? _dkBtnBorder : const Color(0xFFD4DAC2);

    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
        decoration: BoxDecoration(
          color: isAcked ? ackBg : bg,
          borderRadius: BorderRadius.circular(isAcked ? 14 : 16),
          border: Border.all(
            color: isAcked ? ackBorder : borderColor,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: isAcked
            ? Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                child: Row(
                  children: [
                    Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: ackIconBg,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.check_rounded,
                        size: 16,
                        color: ackIconFg,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Doctor approved',
                            style: TextStyle(
                              color: ackTitle,
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            'Okay to save · Flagged for ${primary.matchedProfileItem}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: ackSub,
                              fontSize: 11.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    _PressScaleTile(
                      pressedScale: 0.95,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        setState(() => med.acknowledgedConflictKey = null);
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: pillBg,
                          borderRadius: BorderRadius.circular(99),
                          border: Border.all(color: undoBorder),
                        ),
                        child: Text(
                          'Undo',
                          style: TextStyle(
                            color: ackTitle,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              )
            : IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(width: 3.5, color: stripeColor),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // Structured header row
                            Row(
                              children: [
                                Container(
                                  width: 26,
                                  height: 26,
                                  decoration: BoxDecoration(
                                    color: badgeBg,
                                    shape: BoxShape.circle,
                                  ),
                                  child: Icon(
                                    isAllergy
                                        ? Icons.warning_amber_rounded
                                        : Icons.info_outline_rounded,
                                    size: 15,
                                    color: accentColor,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    isAllergy
                                        ? 'Allergy alert'
                                        : 'Health caution',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: accentColor,
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Flexible(
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 9,
                                      vertical: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color: pillBg,
                                      borderRadius: BorderRadius.circular(99),
                                      border: Border.all(color: borderColor),
                                    ),
                                    child: Text(
                                      primary.matchedProfileItem,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: accentColor,
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            // Clean body copy
                            Text(
                              primary.reason,
                              style: TextStyle(
                                color: bodyColor,
                                fontSize: 12.5,
                                height: 1.4,
                              ),
                            ),
                            if (alerts.length > 1)
                              for (final extra in alerts.skip(1))
                                Padding(
                                  padding: const EdgeInsets.only(top: 4),
                                  child: Text(
                                    '• ${extra.matchedProfileItem}: ${extra.reason}',
                                    style: TextStyle(
                                      color: bodyColor,
                                      fontSize: 12,
                                      height: 1.35,
                                    ),
                                  ),
                                ),
                            const SizedBox(height: 12),
                            // Full-width tactile override button
                            _PressScaleTile(
                              pressedScale: 0.97,
                              onTap: () {
                                HapticFeedback.selectionClick();
                                setState(() {
                                  med.acknowledgedConflictKey =
                                      MedicationSafetyChecker.buildAckKey(
                                    med.nameController.text,
                                    alerts,
                                  );
                                });
                              },
                              child: Container(
                                width: double.infinity,
                                height: 40,
                                decoration: BoxDecoration(
                                  color: pillBg,
                                  borderRadius: BorderRadius.circular(11),
                                  border: Border.all(color: borderColor),
                                  boxShadow: isDark
                                      ? null
                                      : const [
                                          BoxShadow(
                                            color: Color(0x0D000000),
                                            blurRadius: 6,
                                            offset: Offset(0, 2),
                                          ),
                                        ],
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                  ),
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Icon(
                                        Icons.verified_user_outlined,
                                        size: 15,
                                        color: accentColor,
                                      ),
                                      const SizedBox(width: 7),
                                      Flexible(
                                        child: Text(
                                          'My doctor approved this',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: accentColor,
                                            fontSize: 13,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
      ),
    );
  }

  InputDecoration _cleanInputDecoration({
    required String hint,
    required bool isDark,
    bool isFlagged = false,
    bool isError = false,
  }) {
    final fillColor = isDark ? _dkRecessed : const Color(0xFFF5F4EE);
    final hasAccentBorder = isError || isFlagged;
    final borderColor = isError
        ? (isDark ? _dkDanger : _light.danger)
        : (isFlagged
            ? (isDark ? _dkStatusAmber : _flagBorderAmber)
            : Colors.transparent);
    final focusColor = isError
        ? (isDark ? _dkDanger : _light.danger)
        : (isDark ? _dkFocusedBorder : const Color(0xFF2D6A4F));
    return InputDecoration(
      hintText: hint,
      hintStyle: TextStyle(
        color: isDark ? _dkTextMuted : const Color(0xFF8C8E98),
        fontSize: 13.5,
      ),
      filled: true,
      fillColor: fillColor,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: hasAccentBorder
            ? BorderSide(color: borderColor, width: 1.2)
            : BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: hasAccentBorder
            ? BorderSide(color: borderColor, width: 1.2)
            : BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(
          color: focusColor,
          width: 1.2,
        ),
      ),
    );
  }

  Widget _buildFieldLabel(String label, bool isDark) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: isDark ? _dkLabel : const Color(0xFF5E616B),
          fontSize: 12.5,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }

  IconData _slotIcon(String slot) {
    switch (slot) {
      case 'morning':
        return Icons.wb_sunny_outlined;
      case 'afternoon':
        return Icons.light_mode_outlined;
      case 'evening':
        return Icons.wb_twilight_rounded;
      case 'night':
        return Icons.bedtime_outlined;
      default:
        return Icons.schedule_rounded;
    }
  }

  Widget _buildRoutineTile(_EditableMedication med, String slot, bool isDark) {
    final selected = med.selectedSlots[slot] == true;
    final label = NotificationService.formatSlotLabel(slot);
    final timeStr = _formatTime12Short(
      med.slotTimes[slot] ??
          _savedDefaultSlotTimes[slot] ??
          NotificationService.defaultSlotTimes[slot]!,
    );

    final bg = isDark
        ? (selected ? _dkTextChip : _dkRecessed)
        : (selected ? const Color(0xFFE7F2EC) : const Color(0xFFF5F4EE));
    final border = !isDark && selected
        ? Border.all(color: const Color(0xFF2D6A4F), width: 1.2)
        : null;
    final iconColor = isDark
        ? (selected ? _dkCanvas : _dkTileUnselected)
        : (selected ? const Color(0xFF163829) : const Color(0xFF6E7180));
    final labelColor = isDark
        ? (selected ? _dkCanvas : _dkTileUnselected)
        : (selected ? const Color(0xFF163829) : const Color(0xFF444750));
    final timeColor = isDark
        ? (selected ? const Color(0xFF4F5260) : _dkTileTimeUnselected)
        : (selected ? const Color(0xFF2D6A4F) : const Color(0xFF7B7E88));

    return _PressScaleTile(
      onTap: () {
        HapticFeedback.selectionClick();
        setState(() {
          _validationError = null;
          med.selectedSlots[slot] = !selected;
          med.scheduleType = med.hasAnySelectedSlot ? 'daily' : 'needs_review';
        });
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(14),
          border: border,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              _slotIcon(slot),
              size: 18,
              color: iconColor,
            ),
            const SizedBox(height: 5),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                label,
                maxLines: 1,
                style: TextStyle(
                  color: labelColor,
                  fontSize: 11.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ),
            const SizedBox(height: 2),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                timeStr,
                maxLines: 1,
                style: TextStyle(
                  color: timeColor,
                  fontSize: 10.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSegmentedMode({
    required bool isAsNeeded,
    required bool isDark,
    required ValueChanged<bool> onChanged,
  }) {
    Widget segment(String label, bool active, VoidCallback onTap) {
      return GestureDetector(
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
          decoration: BoxDecoration(
            color: active
                ? (isDark ? _dkTextChip : const Color(0xFFFFFFFF))
                : Colors.transparent,
            borderRadius: BorderRadius.circular(99),
            boxShadow: active && !isDark
                ? const [
                    BoxShadow(
                      color: Color(0x14000000),
                      blurRadius: 6,
                      offset: Offset(0, 2),
                    ),
                  ]
                : null,
          ),
          child: Text(
            label,
            style: TextStyle(
              color: active
                  ? (isDark ? _dkCanvas : const Color(0xFF18241D))
                  : (isDark ? _dkTileUnselected : const Color(0xFF646770)),
              fontSize: 11.5,
              fontWeight: active ? FontWeight.w700 : FontWeight.w600,
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: isDark ? _dkRecessed : const Color(0xFFECEAE2),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          segment('Scheduled', !isAsNeeded, () => onChanged(false)),
          segment('As needed', isAsNeeded, () => onChanged(true)),
        ],
      ),
    );
  }

  Widget _buildMedicationCard(
    int index,
    _EditableMedication med,
    bool isDark,
  ) {
    final bool nameEmpty = med.nameController.text.trim().isEmpty;
    final bool nameError = _didAttemptSave && nameEmpty;
    final bool scheduleUnclear = !med.isAsNeeded && !med.hasAnySelectedSlot;

    final int? parsedDuration = NotificationService.parseNullableDurationDays(
      med.durationController.text.trim(),
    );
    final bool isCustomSelected = med.isCustomDuration ||
        (parsedDuration != null &&
            !_EditableMedication.presetDurations.contains(parsedDuration));
    final bool customDaysError = _didAttemptSave &&
        !med.isAsNeeded &&
        isCustomSelected &&
        parsedDuration == null;
    final bool hasOcrReviewFlag =
        med.unclearFields.isNotEmpty && (nameEmpty || scheduleUnclear);
    final bool needsReview = hasOcrReviewFlag || nameError || scheduleUnclear;
    final String selectedDurationValue = isCustomSelected
        ? 'custom'
        : (parsedDuration != null ? parsedDuration.toString() : 'daily');

    const mealOptions = [
      ('any', 'Any time'),
      ('before_meal', 'Before meal'),
      ('with_meal', 'With meal'),
      ('after_meal', 'After meal'),
    ];

    final cardSurface = isDark ? _dkCardSurface : const Color(0xFFFFFFFF);
    final cardBorder = isDark ? _dkBorder : const Color(0xFFE6E4DC);
    final titleColor = isDark ? _dkTextBright : const Color(0xFF14161B);
    final subColor = isDark ? _dkTextSecondary : const Color(0xFF6E717C);
    final mutedColor = isDark ? _dkTextMuted : const Color(0xFF7B7E88);
    final labelColor = isDark ? _dkLabel : const Color(0xFF7B7E88);
    final dangerColor = isDark ? _dkDanger : _light.danger;
    final railColor = needsReview ? _dkStatusAmber : _dkEmerald;

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      decoration: BoxDecoration(
        color: cardSurface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: cardBorder),
        boxShadow: isDark
            ? null
            : const [
                BoxShadow(
                  color: Color(0x0D18241D),
                  blurRadius: 12,
                  offset: Offset(0, 4),
                ),
              ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header with 3px vertical status rail + uppercase index + quiet trash icon
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Container(
                  width: 3,
                  constraints: const BoxConstraints(minHeight: 18),
                  decoration: BoxDecoration(
                    color: railColor,
                    borderRadius: BorderRadius.circular(99),
                  ),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        'MEDICATION ${index + 1}',
                        style: TextStyle(
                          color: labelColor,
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.8,
                        ),
                      ),
                      if (hasOcrReviewFlag)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: _dkStatusAmberBg,
                            borderRadius: BorderRadius.circular(99),
                          ),
                          child: Text(
                            'Needs review',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: isDark ? _dkStatusAmber : _reviewAmber,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                IconButton(
                  icon: Icon(
                    Icons.delete_outline_rounded,
                    color: isDark ? _dkTextSecondary : mutedColor,
                    size: 19,
                  ),
                  highlightColor: dangerColor.withValues(alpha: 0.14),
                  splashColor: dangerColor.withValues(alpha: 0.12),
                  splashRadius: 18,
                  tooltip: 'Remove medication',
                  onPressed: () => _removeMedication(index),
                  padding: EdgeInsets.zero,
                  constraints:
                      const BoxConstraints(minWidth: 32, minHeight: 32),
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),

          // Medicine name field matching Strength & Duration recessed styling
          _buildFieldLabel('Medicine name', isDark),
          TextField(
            controller: med.nameController,
            onChanged: (value) {
              setState(() {
                _validationError = null;
                final updatedAlerts = MedicationSafetyChecker.check(
                  medicineName: value,
                  drugAllergies: _userAllergies,
                  healthConditions: _userConditions,
                );
                if (!med.isConflictAcknowledged(updatedAlerts)) {
                  med.acknowledgedConflictKey = null;
                }
              });
            },
            style: TextStyle(
              color: isDark ? const Color(0xFFFFFFFF) : const Color(0xFF14161B),
              fontSize: 16,
              fontWeight: FontWeight.w600,
              height: 1.2,
            ),
            decoration: InputDecoration(
              filled: true,
              fillColor:
                  isDark ? const Color(0xFF131419) : const Color(0xFFF5F4EE),
              hintText: 'e.g., Thyronorm',
              hintStyle: TextStyle(
                color: isDark
                    ? const Color(0xFF8C8F9E)
                    : const Color(0xFF8E919B),
                fontSize: 15,
                fontWeight: FontWeight.w500,
              ),
              isDense: true,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: nameError
                    ? BorderSide(color: dangerColor, width: 1.2)
                    : BorderSide.none,
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: nameError
                    ? BorderSide(color: dangerColor, width: 1.2)
                    : BorderSide.none,
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(
                  color: nameError
                      ? dangerColor
                      : (isDark
                          ? const Color(0xFF4A4E60)
                          : const Color(0xFF18241D)),
                  width: 1.2,
                ),
              ),
            ),
          ),
          if (nameError)
            Padding(
              padding: const EdgeInsets.only(top: 5),
              child: Text(
                'Enter a medicine name',
                style: TextStyle(color: dangerColor, fontSize: 11.5),
              ),
            ),
          AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: _buildSafetyAlertBanner(med, _alertsForMed(med), isDark),
          ),
          const SizedBox(height: 14),

          // Compact 2-Column Metadata Row (Strength + Duration)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildFieldLabel('Strength', isDark),
                    TextField(
                      controller: med.dosageController,
                      onChanged: (_) => setState(() {}),
                      style: TextStyle(
                        color: titleColor,
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                      ),
                      decoration: _cleanInputDecoration(
                        hint: 'e.g., 50 mcg',
                        isDark: isDark,
                      ),
                    ),
                  ],
                ),
              ),
              if (!med.isAsNeeded) ...[
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _buildFieldLabel('Duration', isDark),
                      DropdownButtonFormField<String>(
                        key: ValueKey('duration-${med.id}-$selectedDurationValue'),
                        initialValue: selectedDurationValue,
                        isExpanded: true,
                        dropdownColor:
                            isDark ? const Color(0xFF23252E) : Colors.white,
                        icon: Icon(
                          Icons.keyboard_arrow_down_rounded,
                          color: subColor,
                          size: 18,
                        ),
                        style: TextStyle(
                          color: titleColor,
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                        ),
                        decoration: _cleanInputDecoration(
                          hint: 'Duration',
                          isDark: isDark,
                        ),
                        items: const [
                          DropdownMenuItem(value: '3', child: Text('3 days')),
                          DropdownMenuItem(value: '5', child: Text('5 days')),
                          DropdownMenuItem(value: '7', child: Text('7 days')),
                          DropdownMenuItem(value: '14', child: Text('14 days')),
                          DropdownMenuItem(value: 'daily', child: Text('Daily')),
                          DropdownMenuItem(
                            value: 'custom',
                            child: Text('Custom'),
                          ),
                        ],
                        onChanged: (value) {
                          if (value == null) return;
                          HapticFeedback.selectionClick();
                          setState(() {
                            if (value == 'custom') {
                              med.isCustomDuration = true;
                            } else if (value == 'daily') {
                              med.isCustomDuration = false;
                              med.durationController.clear();
                            } else {
                              med.isCustomDuration = false;
                              med.durationController.text = value;
                            }
                          });
                        },
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
          if (!med.isAsNeeded)
            AnimatedSize(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topLeft,
              child: isCustomSelected
                  ? Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: SizedBox(
                        width: 140,
                        child: TextField(
                          controller: med.durationController,
                          keyboardType: TextInputType.number,
                          onChanged: (_) => setState(() {}),
                          style: TextStyle(color: titleColor, fontSize: 14),
                          decoration: _cleanInputDecoration(
                            hint: 'Days',
                            isDark: isDark,
                            isError: customDaysError,
                          ),
                        ),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
          const SizedBox(height: 16),

          // Schedule Header with inline amber "Pick at least 1" + Segmented Pill
          Row(
            children: [
              Flexible(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 2,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      'Schedule',
                      style: TextStyle(
                        color: isDark ? _dkLabel : subColor,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (scheduleUnclear)
                      Text(
                        'Pick at least 1',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: isDark ? _dkStatusAmber : _reviewAmber,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: _buildSegmentedMode(
                  isAsNeeded: med.isAsNeeded,
                  isDark: isDark,
                  onChanged: (asNeeded) {
                    setState(() {
                      _validationError = null;
                      if (asNeeded) {
                        med.scheduleType = 'as_needed';
                        for (final s in NotificationService.validSlots) {
                          med.selectedSlots[s] = false;
                        }
                      } else {
                        med.scheduleType = med.hasAnySelectedSlot
                            ? 'daily'
                            : 'needs_review';
                      }
                    });
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),

          // 4-Icon Routine Grid or As needed slim note
          AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: med.isAsNeeded
                ? Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 11,
                    ),
                    decoration: BoxDecoration(
                      color: isDark ? _dkRecessed : const Color(0xFFF5F4EE),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.notifications_off_outlined,
                          size: 15,
                          color: subColor,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'No scheduled reminders — log whenever needed',
                            style: TextStyle(
                              color: subColor,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: _buildRoutineTile(med, 'morning', isDark),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _buildRoutineTile(med, 'afternoon', isDark),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _buildRoutineTile(med, 'evening', isDark),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _buildRoutineTile(med, 'night', isDark),
                          ),
                        ],
                      ),
                      if (med.hasAnySelectedSlot) ...[
                        const SizedBox(height: 12),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: NotificationService.validSlots
                              .where((slot) => med.selectedSlots[slot] == true)
                              .map((slot) {
                            return SizedBox(
                              width: 140,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  _buildFieldLabel(
                                    '${NotificationService.formatSlotLabel(slot)} dose',
                                    isDark,
                                  ),
                                  TextField(
                                    controller: med.slotDoseControllers[slot],
                                    keyboardType:
                                        const TextInputType.numberWithOptions(
                                      decimal: true,
                                    ),
                                    style: TextStyle(
                                      color: titleColor,
                                      fontSize: 13.5,
                                    ),
                                    decoration: _cleanInputDecoration(
                                      hint: 'e.g., 1',
                                      isDark: isDark,
                                    ).copyWith(
                                      suffixText: 'tab',
                                      suffixStyle: TextStyle(
                                        color: isDark ? _dkLabel : mutedColor,
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            );
                          }).toList(),
                        ),
                      ],
                    ],
                  ),
          ),
          const SizedBox(height: 16),

          // One-Tap Meal Timing Pill Bar (borderless recessed when unselected)
          _buildFieldLabel('Meal timing', isDark),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: mealOptions.map((opt) {
              final (value, label) = opt;
              final selected = med.mealTiming == value;
              final chipBg = isDark
                  ? (selected ? _dkTextChip : _dkRecessed)
                  : (selected
                      ? const Color(0xFFE7F2EC)
                      : const Color(0xFFF5F4EE));
              final chipBorder = !isDark && selected
                  ? Border.all(color: const Color(0xFF2D6A4F), width: 1.2)
                  : null;
              final chipText = isDark
                  ? (selected ? _dkCanvas : _dkTileUnselected)
                  : (selected
                      ? const Color(0xFF163829)
                      : const Color(0xFF444750));
              return GestureDetector(
                onTap: () {
                  HapticFeedback.selectionClick();
                  setState(() => med.mealTiming = value);
                },
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  curve: Curves.easeOutCubic,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 13,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: chipBg,
                    borderRadius: BorderRadius.circular(99),
                    border: chipBorder,
                  ),
                  child: Text(
                    label,
                    style: TextStyle(
                      color: chipText,
                      fontSize: 12.5,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader(BuildContext context, bool isDark) {
    final topInset = MediaQuery.paddingOf(context).top;
    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(8, topInset + 10, 16, 14),
      decoration: BoxDecoration(
        color: isDark ? _dkCanvas : _light.surface,
        borderRadius: isDark
            ? BorderRadius.zero
            : const BorderRadius.vertical(bottom: Radius.circular(28)),
        border: Border(
          bottom: BorderSide(
            color: isDark ? _dkDivider : _light.border,
            width: 1,
          ),
        ),
        boxShadow: isDark
            ? null
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.04),
                  blurRadius: 16,
                  offset: const Offset(0, 6),
                ),
              ],
      ),
      child: Row(
        children: [
          IconButton(
            onPressed: () => Navigator.of(context).pop(),
            icon: Icon(
              Icons.arrow_back_rounded,
              color: isDark ? _dkText : _light.inkPrimary,
            ),
            tooltip: 'Back',
          ),
          const SizedBox(width: 2),
          Expanded(
            child: Text(
              'Scan Prescription',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: isDark ? _dkText : _light.inkPrimary,
                fontSize: 20,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.3,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final canExtract = !_isLoading && _image != null;

    final canvasColor = isDark ? _dkCanvas : _light.canvas;
    final titleColor = isDark ? _dkText : _light.inkPrimary;
    final subColor = isDark ? _dkTextSecondary : _light.inkSecondary;
    final captionColor = isDark ? _dkTextMuted : const Color(0xFF6E717C);
    final dangerColor = isDark ? _dkDanger : _light.danger;
    final dangerBg = isDark ? _dkDangerBg : const Color(0xFFF9EAEA);
    final dangerBorder = isDark
        ? _dkDangerBorder
        : _light.danger.withValues(alpha: 0.45);

    final overlayStyle = isDark
        ? const SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: Brightness.light,
            statusBarBrightness: Brightness.dark,
            systemNavigationBarColor: _dkCanvas,
            systemNavigationBarIconBrightness: Brightness.light,
            systemNavigationBarDividerColor: Colors.transparent,
            systemNavigationBarContrastEnforced: false,
          )
        : SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: Brightness.dark,
            statusBarBrightness: Brightness.light,
            systemNavigationBarColor: _light.canvas,
            systemNavigationBarIconBrightness: Brightness.dark,
            systemNavigationBarDividerColor: Colors.transparent,
            systemNavigationBarContrastEnforced: false,
          );

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlayStyle,
      child: Scaffold(
        backgroundColor: canvasColor,
        body: Column(
          children: [
            _buildHeader(context, isDark),
            Expanded(
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(
                  16,
                  16,
                  16,
                  _draftMeds.isEmpty ? 28 + bottomInset : 20,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Hero Photo Frame (empty dropzone OR zoomable preview + Change photo pill)
                    KeyedSubtree(
                      key: _wkUploadKey,
                      child: _image == null
                          ? _PressScaleTile(
                        pressedScale: 0.98,
                        onTap: () {
                          HapticFeedback.selectionClick();
                          _showImageSourceSheet();
                        },
                        child: CustomPaint(
                          painter: _DashedRoundedBorderPainter(
                            color: isDark ? _dkDash : _light.accent,
                            borderRadius: isDark ? 18 : 20,
                            strokeWidth: 1.5,
                            dashWidth: 7,
                            dashGap: 5,
                          ),
                          child: Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(24),
                            decoration: BoxDecoration(
                              color: isDark ? _dkSurface : _light.surface,
                              borderRadius:
                                  BorderRadius.circular(isDark ? 18 : 20),
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (isDark)
                                  Container(
                                    width: 64,
                                    height: 64,
                                    decoration: const BoxDecoration(
                                      color: Color(0xFF252730),
                                      shape: BoxShape.circle,
                                    ),
                                    child: const Icon(
                                      Icons.document_scanner_outlined,
                                      size: 28,
                                      color: _dkEmerald,
                                    ),
                                  )
                                else
                                  Image.asset(
                                    'assets/images/rx_scan.png',
                                    height: 60,
                                    fit: BoxFit.contain,
                                    errorBuilder: (_, _, _) => Container(
                                      width: 60,
                                      height: 60,
                                      decoration: BoxDecoration(
                                        color: Colors.white,
                                        shape: BoxShape.circle,
                                        border:
                                            Border.all(color: _light.border),
                                      ),
                                      child: Icon(
                                        Icons.document_scanner_outlined,
                                        size: 28,
                                        color: _light.accentDeep,
                                      ),
                                    ),
                                  ),
                                const SizedBox(height: 14),
                                Text(
                                  'Upload prescription',
                                  style: TextStyle(
                                    color: titleColor,
                                    fontSize: 16,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  'Take a photo or choose from gallery',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: isDark
                                        ? const Color(0xFF8E909E)
                                        : _light.inkSecondary,
                                    fontSize: 13,
                                  ),
                                ),
                                const SizedBox(height: 14),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                    vertical: 9,
                                  ),
                                  decoration: BoxDecoration(
                                    color: isDark
                                        ? const Color(0xFF252730)
                                        : _light.accentSoft,
                                    borderRadius: BorderRadius.circular(99),
                                    border: Border.all(
                                      color: isDark
                                          ? _dkBtnBorder
                                          : const Color(0xFFC8D0B6),
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.add_a_photo_outlined,
                                        size: 16,
                                        color: isDark
                                            ? _dkTextChip
                                            : _light.inkPrimary,
                                      ),
                                      const SizedBox(width: 7),
                                      Text(
                                        'Tap to upload',
                                        style: TextStyle(
                                          color: isDark
                                              ? _dkTextChip
                                              : _light.inkPrimary,
                                          fontSize: 13,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      )
                          : Container(
                        width: double.infinity,
                        height: 220,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(
                            color: isDark
                                ? _dkBorder
                                : const Color(0xFFE2E0D6),
                            width: 1.0,
                          ),
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(17),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              // Full-photo tap opens zoomable viewer
                              GestureDetector(
                                key: const ValueKey('rx_photo_preview_tap'),
                                behavior: HitTestBehavior.opaque,
                                onTap: _openFullScreenPhoto,
                                child: Image.file(
                                  _image!,
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, _, _) => Container(
                                    color: isDark
                                        ? _dkSurface
                                        : const Color(0xFFF5F4EE),
                                    child: Center(
                                      child: Icon(
                                        Icons.receipt_long_outlined,
                                        size: 40,
                                        color: captionColor,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              // Subtle bottom scrim for overlay legibility
                              const Positioned(
                                left: 0,
                                right: 0,
                                bottom: 0,
                                height: 88,
                                child: IgnorePointer(
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      gradient: LinearGradient(
                                        begin: Alignment.topCenter,
                                        end: Alignment.bottomCenter,
                                        colors: [
                                          Colors.transparent,
                                          Color(0x99000000),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              // Bottom-left "Tap to zoom" hint chip (passes taps to photo viewer)
                              Positioned(
                                left: 12,
                                bottom: 12,
                                child: IgnorePointer(
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 6,
                                    ),
                                    decoration: BoxDecoration(
                                      color: const Color(0x9916171C),
                                      borderRadius: BorderRadius.circular(99),
                                      border: Border.all(
                                        color: Colors.white
                                            .withValues(alpha: 0.14),
                                      ),
                                    ),
                                    child: const Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.zoom_in_rounded,
                                          size: 14,
                                          color: Colors.white,
                                        ),
                                        SizedBox(width: 5),
                                        Text(
                                          'Tap to zoom',
                                          style: TextStyle(
                                            color: Colors.white,
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                              // Bottom-right frosted "Change photo" pill (isolated tap handler)
                              Positioned(
                                right: 12,
                                bottom: 12,
                                child: GestureDetector(
                                  key: const ValueKey('rx_change_photo_btn'),
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () {
                                    HapticFeedback.selectionClick();
                                    _showImageSourceSheet();
                                  },
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 7,
                                    ),
                                    decoration: BoxDecoration(
                                      color: const Color(0xCC16171C),
                                      borderRadius: BorderRadius.circular(99),
                                      border: Border.all(
                                        color: Colors.white
                                            .withValues(alpha: 0.16),
                                      ),
                                    ),
                                    child: const Text(
                                      'Change photo',
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),

                    // Borderless Gemini Free Tier privacy caption
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 1.5),
                            child: Icon(
                              Icons.info_outline_rounded,
                              size: 14,
                              color: captionColor,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              'Prescription images are sent to Google Gemini (Free Tier) for extraction, where Google may use or review uploaded data. Use synthetic prescriptions or crop out personal details before uploading.',
                              style: TextStyle(
                                fontSize: 12,
                                color: captionColor,
                                height: 1.35,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    // Show Extract Medications ONLY when no meds have been extracted/added yet
                    if (_draftMeds.isEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 14),
                        child: SizedBox(
                          height: 54,
                          child: isDark
                              ? DecoratedBox(
                                  decoration: BoxDecoration(
                                    gradient: (canExtract || _isLoading)
                                        ? _dkCtaGradient
                                        : null,
                                    color: (canExtract || _isLoading)
                                        ? null
                                        : const Color(0xFF1C1E26),
                                    borderRadius: BorderRadius.circular(16),
                                    border: Border.all(
                                      color: (canExtract || _isLoading)
                                          ? Colors.white
                                              .withValues(alpha: 0.10)
                                          : const Color(0xFF272933),
                                    ),
                                  ),
                                  child: Material(
                                    color: Colors.transparent,
                                    elevation: 0,
                                    child: InkWell(
                                      borderRadius: BorderRadius.circular(16),
                                      splashColor: const Color(0x1FFFFFFF),
                                      highlightColor: const Color(0x1FFFFFFF),
                                      onTap: canExtract
                                          ? _analyzePrescription
                                          : null,
                                      child: Center(
                                        child: _isLoading
                                            ? const Row(
                                                mainAxisAlignment:
                                                    MainAxisAlignment.center,
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  SizedBox(
                                                    height: 16,
                                                    width: 16,
                                                    child:
                                                        CircularProgressIndicator(
                                                      color: Colors.white,
                                                      strokeWidth: 2,
                                                    ),
                                                  ),
                                                  SizedBox(width: 10),
                                                  Text(
                                                    'Extracting...',
                                                    style: TextStyle(
                                                      color: Colors.white,
                                                      fontSize: 15.5,
                                                      fontWeight:
                                                          FontWeight.w600,
                                                    ),
                                                  ),
                                                ],
                                              )
                                            : Text(
                                                'Extract Medications',
                                                style: TextStyle(
                                                  color: canExtract
                                                      ? Colors.white
                                                      : const Color(0xFF5E626E),
                                                  fontSize: 15.5,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                      ),
                                    ),
                                  ),
                                )
                              : ElevatedButton(
                                  onPressed:
                                      canExtract ? _analyzePrescription : null,
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: _light.inkPrimary,
                                    foregroundColor: _light.surface,
                                    disabledBackgroundColor: _light.border,
                                    disabledForegroundColor: _light.inkMuted,
                                    elevation: 0,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(16),
                                    ),
                                  ),
                                  child: _isLoading
                                      ? SizedBox(
                                          height: 20,
                                          width: 20,
                                          child: CircularProgressIndicator(
                                            color: _light.surface,
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : const Text(
                                          'Extract Medications',
                                          style: TextStyle(
                                            fontSize: 15,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                ),
                        ),
                      ),

                    if (_errorMessage != null) ...[
                      const SizedBox(height: 14),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: dangerBg,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: dangerBorder),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.error_outline_rounded,
                              color: dangerColor,
                              size: 18,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _errorMessage!,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: titleColor,
                                  height: 1.35,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 22),

                    // Review Medications section header
                    Row(
                      key: _wkReviewHeaderKey,
                      children: [
                        Expanded(
                          child: Text(
                            'Review Medications',
                            style: TextStyle(
                              color: titleColor,
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        Material(
                          color: isDark ? _dkSurface : _light.surface,
                          borderRadius: BorderRadius.circular(99),
                          child: InkWell(
                            onTap: _addManualMedication,
                            borderRadius: BorderRadius.circular(99),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 7,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(99),
                                border: Border.all(
                                  color: isDark ? _dkBtnBorder : _light.border,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.add_rounded,
                                    size: 16,
                                    color: isDark
                                        ? _dkTextChip
                                        : _light.inkPrimary,
                                  ),
                                  const SizedBox(width: 3),
                                  Text(
                                    'Add',
                                    style: TextStyle(
                                      color: isDark
                                          ? _dkTextChip
                                          : _light.inkPrimary,
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),

                    if (_draftMeds.isEmpty)
                      Text(
                        'Extract from a prescription photo or tap + Add to enter a medication manually. Nothing is saved until you confirm.',
                        style: TextStyle(
                          fontSize: 13,
                          color: subColor,
                          height: 1.4,
                        ),
                      )
                    else ...[
                      // Borderless verification caption
                      Padding(
                        padding: const EdgeInsets.fromLTRB(2, 0, 2, 12),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(top: 1.5),
                              child: Icon(
                                Icons.info_outline_rounded,
                                size: 14,
                                color: captionColor,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                'Verify medicine names, dosages, and timings against your prescription before saving.',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: captionColor,
                                  height: 1.35,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      ...List.generate(
                        _draftMeds.length,
                        (index) => _buildMedicationCard(
                          index,
                          _draftMeds[index],
                          isDark,
                        ),
                      ),
                      if (_validationError != null) ...[
                        Container(
                          margin: const EdgeInsets.only(bottom: 12),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: dangerBg,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: isDark
                                  ? _dkDangerBorder
                                  : _light.danger.withValues(alpha: 0.5),
                            ),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                Icons.error_outline_rounded,
                                color: dangerColor,
                                size: 17,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  _validationError!,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: titleColor,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ],
                ),
              ),
            ),
            if (_draftMeds.isNotEmpty)
              Container(
                decoration: BoxDecoration(
                  color: isDark ? _dkCanvas : const Color(0xFFFAF9F4),
                  border: Border(
                    top: BorderSide(
                      color: isDark ? _dkDivider : const Color(0xFFE5E3D8),
                      width: 1,
                    ),
                  ),
                ),
                child: SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                    child: SizedBox(
                      key: _wkSaveKey,
                      width: double.infinity,
                      height: 54,
                      child: isDark
                          ? DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: _isSaving ? null : _dkCtaGradient,
                                color: _isSaving ? _dkDisabledBg : null,
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(
                                  color: _isSaving
                                      ? _dkDisabledBorder
                                      : Colors.white.withValues(alpha: 0.10),
                                ),
                              ),
                              child: Material(
                                color: Colors.transparent,
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(16),
                                  onTap: _isSaving ? null : _confirmAndSave,
                                  child: Center(
                                    child: _isSaving
                                        ? const SizedBox(
                                            height: 18,
                                            width: 18,
                                            child: CircularProgressIndicator(
                                              color: _dkEmerald,
                                              strokeWidth: 2,
                                            ),
                                          )
                                        : Text(
                                            'Confirm & Save',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              color: _isSaving
                                                  ? _dkDisabledFg
                                                  : Colors.white,
                                              fontSize: 15.5,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                  ),
                                ),
                              ),
                            )
                          : ElevatedButton(
                              onPressed: _isSaving ? null : _confirmAndSave,
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFF18241D),
                                foregroundColor: const Color(0xFFFAF9F4),
                                disabledBackgroundColor: _light.border,
                                disabledForegroundColor: _light.inkMuted,
                                elevation: 0,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(16),
                                ),
                              ),
                              child: _isSaving
                                  ? SizedBox(
                                      height: 18,
                                      width: 18,
                                      child: CircularProgressIndicator(
                                        color: _light.inkMuted,
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Text(
                                      'Confirm & Save',
                                      style: TextStyle(
                                        fontSize: 15.5,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                            ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _FullScreenPhotoViewer extends StatefulWidget {
  final File imageFile;

  const _FullScreenPhotoViewer({required this.imageFile});

  @override
  State<_FullScreenPhotoViewer> createState() => _FullScreenPhotoViewerState();
}

class _FullScreenPhotoViewerState extends State<_FullScreenPhotoViewer> {
  final TransformationController _controller = TransformationController();
  Offset _doubleTapPosition = Offset.zero;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _handleDoubleTap() {
    if (_controller.value != Matrix4.identity()) {
      _controller.value = Matrix4.identity();
      return;
    }
    const double scale = 2.5;
    final x = -_doubleTapPosition.dx * (scale - 1);
    final y = -_doubleTapPosition.dy * (scale - 1);
    _controller.value = Matrix4.identity()
      ..translateByDouble(x, y, 0.0, 1.0)
      ..scaleByDouble(scale, scale, 1.0, 1.0);
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
        systemNavigationBarColor: Color(0xFF0A0A0D),
        systemNavigationBarIconBrightness: Brightness.light,
      ),
      child: Scaffold(
        backgroundColor: const Color(0xFF0A0A0D),
        body: Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                onDoubleTapDown: (details) =>
                    _doubleTapPosition = details.localPosition,
                onDoubleTap: _handleDoubleTap,
                child: InteractiveViewer(
                  transformationController: _controller,
                  minScale: 1.0,
                  maxScale: 4.5,
                  child: Center(
                    child: Image.file(
                      widget.imageFile,
                      fit: BoxFit.contain,
                      errorBuilder: (_, _, _) => const Icon(
                        Icons.broken_image_outlined,
                        color: Colors.white54,
                        size: 48,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: SafeArea(
                bottom: false,
                child: Container(
                  padding: const EdgeInsets.fromLTRB(18, 8, 8, 8),
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0xAA0A0A0D), Colors.transparent],
                    ),
                  ),
                  child: Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'Prescription',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Close',
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(
                          Icons.close_rounded,
                          color: Colors.white,
                          size: 24,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PressScaleTile extends StatefulWidget {
  final Widget child;
  final VoidCallback onTap;
  final double pressedScale;

  const _PressScaleTile({
    required this.child,
    required this.onTap,
    this.pressedScale = 0.96,
  });

  @override
  State<_PressScaleTile> createState() => _PressScaleTileState();
}

class _PressScaleTileState extends State<_PressScaleTile> {
  bool _pressed = false;

  void _setPressed(bool value) {
    if (_pressed == value || !mounted) return;
    setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (_) => _setPressed(true),
      onPointerUp: (_) => _setPressed(false),
      onPointerCancel: (_) => _setPressed(false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: _pressed ? widget.pressedScale : 1.0,
          duration: const Duration(milliseconds: 110),
          curve: Curves.easeOutCubic,
          child: widget.child,
        ),
      ),
    );
  }
}

class _DashedRoundedBorderPainter extends CustomPainter {
  final Color color;
  final double borderRadius;
  final double strokeWidth;
  final double dashWidth;
  final double dashGap;

  const _DashedRoundedBorderPainter({
    required this.color,
    required this.borderRadius,
    this.strokeWidth = 1.5,
    this.dashWidth = 7,
    this.dashGap = 5,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = strokeWidth
      ..style = PaintingStyle.stroke;

    final rrect = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(borderRadius),
    );
    final path = Path()..addRRect(rrect);

    for (final PathMetric metric in path.computeMetrics()) {
      double distance = 0;
      while (distance < metric.length) {
        final double next = (distance + dashWidth).clamp(0, metric.length);
        canvas.drawPath(metric.extractPath(distance, next), paint);
        distance += dashWidth + dashGap;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DashedRoundedBorderPainter oldDelegate) {
    return oldDelegate.color != color ||
        oldDelegate.borderRadius != borderRadius ||
        oldDelegate.strokeWidth != strokeWidth ||
        oldDelegate.dashWidth != dashWidth ||
        oldDelegate.dashGap != dashGap;
  }
}
