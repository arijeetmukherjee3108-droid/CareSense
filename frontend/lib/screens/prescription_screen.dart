import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' show PathMetric;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:frontend/core/api_constants.dart';
import 'package:frontend/core/home_palette.dart';
import 'package:frontend/services/medication_safety_checker.dart';
import 'package:frontend/services/notification_service.dart';
import 'package:frontend/services/sync_service.dart';
import 'package:frontend/widgets/care_sense_toast.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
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
  const PrescriptionScreen({super.key});

  @override
  State<PrescriptionScreen> createState() => _PrescriptionScreenState();
}

class _PrescriptionScreenState extends State<PrescriptionScreen> {
  static const Color _privacyBg = Color(0xFFF4F5EA);
  static const Color _reviewPillBg = Color(0xFFFDF3E1);
  static const Color _reviewAmber = Color(0xFF9A6316);
  static const Color _flagBorderAmber = Color(0xFFC68A2B);

  final HomePalette _p = HomePalette.active;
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

  @override
  void initState() {
    super.initState();
    _loadDefaultSlotTimes();
    _loadHealthProfile();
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
      final morning = prefs.getString('morning_dose_time');
      final afternoon = prefs.getString('afternoon_dose_time');
      final evening = prefs.getString('evening_dose_time');
      final night = prefs.getString('night_dose_time');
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

  void _showImageSourceSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: _p.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (context) => SafeArea(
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
                    color: _p.border,
                    borderRadius: BorderRadius.circular(99),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'Upload prescription',
                style: TextStyle(
                  color: _p.inkPrimary,
                  fontSize: 19,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.3,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Use a clear, well-lit photo so medicine names scan accurately.',
                style: TextStyle(
                  color: _p.inkSecondary,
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
                        Navigator.pop(context);
                        _pickImage(ImageSource.camera);
                      },
                      child: Container(
                        padding: const EdgeInsets.all(18),
                        decoration: BoxDecoration(
                          color: _p.inkPrimary,
                          borderRadius: BorderRadius.circular(20),
                          boxShadow: [
                            BoxShadow(
                              color: _p.inkPrimary.withValues(alpha: 0.16),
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
                                color: _p.surface.withValues(alpha: 0.12),
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                Icons.camera_alt_outlined,
                                color: _p.surface,
                                size: 22,
                              ),
                            ),
                            const SizedBox(height: 16),
                            Text(
                              'Take photo',
                              style: TextStyle(
                                color: _p.surface,
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Use camera',
                              style: TextStyle(
                                color: _p.border,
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
                        Navigator.pop(context);
                        _pickImage(ImageSource.gallery);
                      },
                      child: Container(
                        padding: const EdgeInsets.all(18),
                        decoration: BoxDecoration(
                          color: _p.accentSoft,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: _p.border),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(
                              width: 44,
                              height: 44,
                              decoration: BoxDecoration(
                                color: _p.surface,
                                shape: BoxShape.circle,
                                border: Border.all(color: _p.border),
                              ),
                              child: Icon(
                                Icons.photo_library_outlined,
                                color: _p.accentDeep,
                                size: 22,
                              ),
                            ),
                            const SizedBox(height: 16),
                            Text(
                              'Gallery',
                              style: TextStyle(
                                color: _p.inkPrimary,
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Pick from photos',
                              style: TextStyle(
                                color: _p.inkSecondary,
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

      final response = await request.send();
      final respStr = await response.stream.bytesToString();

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
      final msg = 'Network error: $e';
      setState(() => _errorMessage = msg);
      if (mounted) {
        showCareSenseToast(context, msg, isError: true);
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
      final String existingMedsJson =
          prefs.getString('saved_medications') ?? '[]';
      final List<dynamic> existingMeds = jsonDecode(existingMedsJson);
      existingMeds.addAll(confirmedMeds);
      await prefs.setString('saved_medications', jsonEncode(existingMeds));

      final String existingPrescriptionsJson =
          prefs.getString('saved_prescriptions') ?? '[]';
      final List<dynamic> existingPrescriptions =
          jsonDecode(existingPrescriptionsJson);
      existingPrescriptions.add({
        'date': nowIso,
        'imagePath': _image?.path ?? '',
        'medicines': confirmedMeds,
      });
      await prefs.setString(
        'saved_prescriptions',
        jsonEncode(existingPrescriptions),
      );
      SyncService.syncCompletedTick.value++;

      try {
        await NotificationService().scheduleMedicationReminders(existingMeds);
      } catch (e) {
        debugPrint('Notification scheduling failed: $e');
      }

      // Fire-and-forget cloud sync
      SyncService.syncAll();

      if (mounted) {
        showCareSenseToast(
          context,
          'Medications saved and reminders updated',
          aboveBottomNav: true,
        );
        Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) {
        showCareSenseToast(context, 'Failed to save medications: $e', isError: true);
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
      builder: (context) => Dialog(
        backgroundColor: _p.surface,
        elevation: 8,
        insetPadding: const EdgeInsets.symmetric(horizontal: 24),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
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
                    decoration: const BoxDecoration(
                      color: Color(0xFFF9EAEA),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.warning_amber_rounded,
                      color: Color(0xFFB84A4A),
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Text(
                      'Doctor approval needed',
                      style: TextStyle(
                        color: Color(0xFF1F2B21),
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
                  color: const Color(0xFFFFFFFF),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: const Color(0xFFD4DAC2)),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (int i = 0; i < flagged.length; i++) ...[
                      Builder(
                        builder: (_) {
                          final entry = flagged[i];
                          final medName = entry.med.nameController.text.trim();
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
                                        ? const Color(0xFFB84A4A)
                                        : const Color(0xFFC5831F),
                                    shape: BoxShape.circle,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      medName,
                                      style: const TextStyle(
                                        color: Color(0xFF1F2B21),
                                        fontSize: 14,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    const SizedBox(height: 1),
                                    Text(
                                      'Conflicts with $conflictNames',
                                      style: const TextStyle(
                                        color: Color(0xFF58695A),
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
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 8),
                          child: Divider(
                            height: 1,
                            thickness: 1,
                            color: Color(0xFFECEFD9),
                          ),
                        ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 14),
              const Text(
                "Has your doctor confirmed that it's safe for you to take this?",
                style: TextStyle(
                  color: Color(0xFF58695A),
                  fontSize: 13.5,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                height: 48,
                child: ElevatedButton.icon(
                  onPressed: () => Navigator.pop(context, true),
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
                  onPressed: () => Navigator.pop(context, false),
                  style: TextButton.styleFrom(
                    backgroundColor: const Color(0xFFECEFD9),
                    foregroundColor: const Color(0xFF1F2B21),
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
      ),
    );
  }

  Widget _buildSafetyAlertBanner(
    _EditableMedication med,
    List<MedicationSafetyAlert> alerts,
  ) {
    if (alerts.isEmpty) return const SizedBox.shrink();

    final primary = alerts.first;
    final bool isAllergy = primary.severity == SafetyAlertSeverity.allergy;
    final bool isAcked = med.isConflictAcknowledged(alerts);

    final Color bg = isAllergy
        ? const Color(0xFFFDF3F3)
        : const Color(0xFFFEF8EC);
    final Color borderColor = isAllergy
        ? const Color(0xFFECC8C8)
        : const Color(0xFFEEDBB6);
    final Color stripeColor = isAllergy
        ? const Color(0xFFB84A4A)
        : const Color(0xFFC5831F);
    final Color badgeBg = isAllergy
        ? const Color(0xFFF8DFDF)
        : const Color(0xFFFBEBC8);
    final Color accentColor = isAllergy
        ? const Color(0xFFB84A4A)
        : const Color(0xFF9A6316);
    final Color bodyColor = isAllergy
        ? const Color(0xFF4E2626)
        : const Color(0xFF5E4114);

    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
        decoration: BoxDecoration(
          color: isAcked ? const Color(0xFFEFF5EC) : bg,
          borderRadius: BorderRadius.circular(isAcked ? 14 : 16),
          border: Border.all(
            color: isAcked ? const Color(0xFFC8D9C3) : borderColor,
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
                      decoration: const BoxDecoration(
                        color: Color(0xFF4D6B4B),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.check_rounded,
                        size: 16,
                        color: Color(0xFFFAFBF7),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Doctor approved',
                            style: TextStyle(
                              color: Color(0xFF1F2B21),
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            'Okay to save · Flagged for ${primary.matchedProfileItem}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Color(0xFF58695A),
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
                          color: const Color(0xFFFFFFFF),
                          borderRadius: BorderRadius.circular(99),
                          border: Border.all(color: const Color(0xFFD4DAC2)),
                        ),
                        child: const Text(
                          'Undo',
                          style: TextStyle(
                            color: Color(0xFF1F2B21),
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
                                      color: const Color(0xFFFFFFFF),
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
                                  color: const Color(0xFFFFFFFF),
                                  borderRadius: BorderRadius.circular(11),
                                  border: Border.all(color: borderColor),
                                  boxShadow: const [
                                    BoxShadow(
                                      color: Color(0x0D000000),
                                      blurRadius: 6,
                                      offset: Offset(0, 2),
                                    ),
                                  ],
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
                                    Text(
                                      'My doctor approved this',
                                      style: TextStyle(
                                        color: accentColor,
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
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
                  ],
                ),
              ),
      ),
    );
  }

  InputDecoration _cleanInputDecoration({
    required String hint,
    bool isFlagged = false,
    bool isError = false,
  }) {
    final borderColor = isError
        ? _p.danger
        : (isFlagged ? _flagBorderAmber : _p.border);
    return InputDecoration(
      hintText: hint,
      hintStyle: TextStyle(color: _p.inkMuted, fontSize: 13.5),
      filled: true,
      fillColor: Colors.white,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: borderColor),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(
          color: borderColor,
          width: (isFlagged || isError) ? 1.4 : 1.0,
        ),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(
          color: isError ? _p.danger : _p.accentDeep,
          width: 1.5,
        ),
      ),
    );
  }

  Widget _buildFieldLabel(String label) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: _p.inkSecondary,
          fontSize: 12,
          fontWeight: FontWeight.w600,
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

  Widget _buildRoutineTile(_EditableMedication med, String slot) {
    final selected = med.selectedSlots[slot] == true;
    final label = NotificationService.formatSlotLabel(slot);
    final timeStr = _formatTime12Short(
      med.slotTimes[slot] ??
          _savedDefaultSlotTimes[slot] ??
          NotificationService.defaultSlotTimes[slot]!,
    );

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
          color: selected ? _p.inkPrimary : Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: selected ? _p.inkPrimary : _p.border,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              _slotIcon(slot),
              size: 19,
              color: selected ? _p.surface : _p.accentDeep,
            ),
            const SizedBox(height: 5),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                label,
                maxLines: 1,
                style: TextStyle(
                  color: selected ? _p.surface : _p.inkPrimary,
                  fontSize: 11.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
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
                  color: selected ? _p.canvas : _p.inkSecondary,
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
            color: active ? _p.inkPrimary : Colors.transparent,
            borderRadius: BorderRadius.circular(99),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: active ? _p.surface : _p.inkSecondary,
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
        color: _p.accentSoft,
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

  Widget _buildMedicationCard(int index, _EditableMedication med) {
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
    final String selectedDurationValue = isCustomSelected
        ? 'custom'
        : (parsedDuration != null ? parsedDuration.toString() : 'daily');

    const mealOptions = [
      ('any', 'Any time'),
      ('before_meal', 'Before meal'),
      ('with_meal', 'With meal'),
      ('after_meal', 'After meal'),
    ];

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _p.surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: _p.border),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.03),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Top bar: icon badge + Medication N + optional Needs review pill + delete icon
          Row(
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: _p.border),
                ),
                child: Icon(
                  Icons.medication_outlined,
                  color: _p.accentDeep,
                  size: 17,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      'Medication ${index + 1}',
                      style: TextStyle(
                        color: _p.inkPrimary,
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (hasOcrReviewFlag)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: _reviewPillBg,
                          borderRadius: BorderRadius.circular(99),
                        ),
                        child: const Text(
                          'Needs review',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: _reviewAmber,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              IconButton(
                icon: Icon(
                  Icons.delete_outline_rounded,
                  color: _p.danger,
                  size: 20,
                ),
                tooltip: 'Remove medication',
                onPressed: () => _removeMedication(index),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
              ),
            ],
          ),
          const SizedBox(height: 10),

          // Editorial Medicine Name Title Field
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
              color: _p.inkPrimary,
              fontSize: 17,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.2,
            ),
            decoration: _cleanInputDecoration(
              hint: 'Medicine name (e.g., Paracetamol 500mg)',
              isError: nameError,
            ).copyWith(
              hintStyle: TextStyle(
                color: _p.inkMuted,
                fontSize: 15,
                fontWeight: FontWeight.w500,
              ),
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
            ),
          ),
          if (nameError)
            Padding(
              padding: const EdgeInsets.only(top: 5, left: 2),
              child: Text(
                'Enter a medicine name',
                style: TextStyle(color: _p.danger, fontSize: 11.5),
              ),
            ),
          AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: _buildSafetyAlertBanner(med, _alertsForMed(med)),
          ),
          const SizedBox(height: 10),

          // Strength / form (optional)
          _buildFieldLabel('Strength / form (optional)'),
          TextField(
            controller: med.dosageController,
            onChanged: (_) => setState(() {}),
            style: TextStyle(color: _p.inkPrimary, fontSize: 14),
            decoration: _cleanInputDecoration(
              hint: 'e.g., 500 mg, 50 mcg, syrup',
            ),
          ),

          // Compact Sage Duration Dropdown
          if (!med.isAsNeeded) ...[
            const SizedBox(height: 14),
            _buildFieldLabel('Duration'),
            DropdownButtonFormField<String>(
              key: ValueKey('duration-${med.id}-$selectedDurationValue'),
              initialValue: selectedDurationValue,
              isExpanded: true,
              dropdownColor: _p.surface,
              icon: Icon(Icons.keyboard_arrow_down_rounded, color: _p.inkMuted),
              style: TextStyle(color: _p.inkPrimary, fontSize: 14),
              decoration: _cleanInputDecoration(
                hint: 'Select duration',
              ),
              items: const [
                DropdownMenuItem(value: '3', child: Text('3 days')),
                DropdownMenuItem(value: '5', child: Text('5 days')),
                DropdownMenuItem(value: '7', child: Text('7 days')),
                DropdownMenuItem(value: '14', child: Text('14 days')),
                DropdownMenuItem(
                  value: 'daily',
                  child: Text('Daily (no end date)'),
                ),
                DropdownMenuItem(value: 'custom', child: Text('Custom')),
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
                          style: TextStyle(color: _p.inkPrimary, fontSize: 14),
                          decoration: _cleanInputDecoration(
                            hint: 'Days',
                            isError: customDaysError,
                          ),
                        ),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
          ],
          const SizedBox(height: 16),

          // Segmented Scheduled | As needed header
          Row(
            children: [
              Text(
                'Schedule',
                style: TextStyle(
                  color: _p.inkSecondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: _buildSegmentedMode(
                      isAsNeeded: med.isAsNeeded,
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
                      color: _privacyBg,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: _p.border),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.notifications_off_outlined,
                          size: 15,
                          color: _p.inkSecondary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'No scheduled reminders — log whenever needed',
                            style: TextStyle(
                              color: _p.inkSecondary,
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
                          Expanded(child: _buildRoutineTile(med, 'morning')),
                          const SizedBox(width: 8),
                          Expanded(child: _buildRoutineTile(med, 'afternoon')),
                          const SizedBox(width: 8),
                          Expanded(child: _buildRoutineTile(med, 'evening')),
                          const SizedBox(width: 8),
                          Expanded(child: _buildRoutineTile(med, 'night')),
                        ],
                      ),
                      if (scheduleUnclear)
                        const Padding(
                          padding: EdgeInsets.only(top: 7, left: 2),
                          child: Text(
                            'Pick at least 1',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: _reviewAmber,
                            ),
                          ),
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
                                  ),
                                  TextField(
                                    controller: med.slotDoseControllers[slot],
                                    keyboardType:
                                        const TextInputType.numberWithOptions(
                                      decimal: true,
                                    ),
                                    style: TextStyle(
                                      color: _p.inkPrimary,
                                      fontSize: 13.5,
                                    ),
                                    decoration:
                                        _cleanInputDecoration(hint: 'e.g., 1')
                                            .copyWith(
                                      suffixText: 'tab',
                                      suffixStyle: TextStyle(
                                        color: _p.inkMuted,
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

          // One-Tap Meal Timing Pill Bar
          _buildFieldLabel('Meal timing'),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: mealOptions.map((opt) {
              final (value, label) = opt;
              final selected = med.mealTiming == value;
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
                    color: selected ? _p.accentDeep : Colors.white,
                    borderRadius: BorderRadius.circular(99),
                    border: Border.all(
                      color: selected ? _p.accentDeep : _p.border,
                    ),
                  ),
                  child: Text(
                    label,
                    style: TextStyle(
                      color: selected ? _p.surface : _p.inkPrimary,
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

  Widget _buildHeader(BuildContext context) {
    final topInset = MediaQuery.paddingOf(context).top;
    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(8, topInset + 10, 16, 14),
      decoration: BoxDecoration(
        color: _p.surface,
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(28)),
        border: Border(bottom: BorderSide(color: _p.border, width: 1)),
        boxShadow: [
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
            icon: Icon(Icons.arrow_back_rounded, color: _p.inkPrimary),
            tooltip: 'Back',
          ),
          const SizedBox(width: 2),
          Expanded(
            child: Text(
              'Scan Prescription',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: _p.inkPrimary,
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
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final canExtract = !_isLoading && _image != null;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.dark,
        statusBarBrightness: Brightness.light,
      ),
      child: Scaffold(
        backgroundColor: _p.canvas,
        body: Column(
          children: [
            _buildHeader(context),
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
                    // Interactive dashed Upload Prescription dropzone
                    _PressScaleTile(
                      pressedScale: 0.98,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        _showImageSourceSheet();
                      },
                      child: _image == null
                          ? CustomPaint(
                              painter: _DashedRoundedBorderPainter(
                                color: _p.accent,
                                borderRadius: 20,
                                strokeWidth: 1.5,
                                dashWidth: 7,
                                dashGap: 5,
                              ),
                              child: Container(
                                width: double.infinity,
                                padding: const EdgeInsets.all(24),
                                decoration: BoxDecoration(
                                  color: _p.surface,
                                  borderRadius: BorderRadius.circular(20),
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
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
                                          border: Border.all(color: _p.border),
                                        ),
                                        child: Icon(
                                          Icons.document_scanner_outlined,
                                          size: 28,
                                          color: _p.accentDeep,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 14),
                                    Text(
                                      'Upload prescription',
                                      style: TextStyle(
                                        color: _p.inkPrimary,
                                        fontSize: 16,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      'Take a photo or choose from gallery',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        color: _p.inkSecondary,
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
                                        color: _p.accentSoft,
                                        borderRadius: BorderRadius.circular(99),
                                        border: Border.all(
                                          color: const Color(0xFFC8D0B6),
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            Icons.add_a_photo_outlined,
                                            size: 16,
                                            color: _p.inkPrimary,
                                          ),
                                          const SizedBox(width: 7),
                                          Text(
                                            'Tap to upload',
                                            style: TextStyle(
                                              color: _p.inkPrimary,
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
                            )
                          : Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: _p.surface,
                                borderRadius: BorderRadius.circular(20),
                                border: Border.all(
                                  color: _p.accent,
                                  width: 1.2,
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withValues(alpha: 0.03),
                                    blurRadius: 12,
                                    offset: const Offset(0, 4),
                                  ),
                                ],
                              ),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(14),
                                child: Stack(
                                  alignment: Alignment.bottomRight,
                                  children: [
                                    SizedBox(
                                      height: 210,
                                      width: double.infinity,
                                      child: Image.file(
                                        _image!,
                                        fit: BoxFit.cover,
                                      ),
                                    ),
                                    Padding(
                                      padding: const EdgeInsets.all(10),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 6,
                                        ),
                                        decoration: BoxDecoration(
                                          color: _p.inkPrimary,
                                          borderRadius:
                                              BorderRadius.circular(99),
                                        ),
                                        child: Text(
                                          'Change photo',
                                          style: TextStyle(
                                            color: _p.surface,
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                    ),
                    const SizedBox(height: 12),

                    // Subtle privacy note
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: _privacyBg,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: _p.border),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.info_outline_rounded,
                            size: 16,
                            color: _p.accentDeep,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Prescription images are sent to Google Gemini (Free Tier) for extraction, where Google may use or review uploaded data. Use synthetic prescriptions or crop out personal details before uploading.',
                              style: TextStyle(
                                fontSize: 12,
                                color: _p.inkSecondary,
                                height: 1.35,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),

                    // Extract Medications CTA
                    SizedBox(
                      height: 52,
                      child: ElevatedButton(
                        onPressed: canExtract ? _analyzePrescription : null,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _p.inkPrimary,
                          foregroundColor: _p.surface,
                          disabledBackgroundColor: _p.border,
                          disabledForegroundColor: _p.inkMuted,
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
                                  color: _p.surface,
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

                    if (_errorMessage != null) ...[
                      const SizedBox(height: 14),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF9EAEA),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: _p.danger.withValues(alpha: 0.45),
                          ),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.error_outline_rounded,
                              color: _p.danger,
                              size: 18,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _errorMessage!,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: _p.inkPrimary,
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
                      children: [
                        Expanded(
                          child: Text(
                            'Review Medications',
                            style: TextStyle(
                              color: _p.inkPrimary,
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        Material(
                          color: _p.surface,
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
                                border: Border.all(color: _p.border),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.add_rounded,
                                    size: 16,
                                    color: _p.inkPrimary,
                                  ),
                                  const SizedBox(width: 3),
                                  Text(
                                    'Add',
                                    style: TextStyle(
                                      color: _p.inkPrimary,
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
                          color: _p.inkSecondary,
                          height: 1.4,
                        ),
                      )
                    else ...[
                      // Single compact verification note
                      Container(
                        margin: const EdgeInsets.only(bottom: 12),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: _privacyBg,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: _p.border),
                        ),
                        child: Text(
                          'Verify medicine names, dosages, and timings against your prescription before saving.',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: _p.inkSecondary,
                            height: 1.35,
                          ),
                        ),
                      ),
                      ...List.generate(
                        _draftMeds.length,
                        (index) => _buildMedicationCard(
                          index,
                          _draftMeds[index],
                        ),
                      ),
                      if (_validationError != null) ...[
                        Container(
                          margin: const EdgeInsets.only(bottom: 12),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF9EAEA),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: _p.danger.withValues(alpha: 0.5),
                            ),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                Icons.error_outline_rounded,
                                color: _p.danger,
                                size: 17,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  _validationError!,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: _p.inkPrimary,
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
                  color: _p.surface,
                  border: Border(
                    top: BorderSide(color: _p.border, width: 1),
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.05),
                      blurRadius: 12,
                      offset: const Offset(0, -4),
                    ),
                  ],
                ),
                child: SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                    child: SizedBox(
                      width: double.infinity,
                      height: 54,
                      child: ElevatedButton.icon(
                        onPressed: _isSaving ? null : _confirmAndSave,
                        icon: _isSaving
                            ? SizedBox(
                                height: 18,
                                width: 18,
                                child: CircularProgressIndicator(
                                  color: _p.inkMuted,
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(
                                Icons.check_circle_outline_rounded,
                                size: 20,
                              ),
                        label: const Text(
                          'Confirm & Save',
                          style: TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _p.inkPrimary,
                          foregroundColor: _p.surface,
                          disabledBackgroundColor: _p.border,
                          disabledForegroundColor: _p.inkMuted,
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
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
