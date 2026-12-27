import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:frontend/core/api_constants.dart';
import 'package:frontend/services/notification_service.dart';
import 'package:frontend/services/sync_service.dart';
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
  })  : nameController = TextEditingController(text: name),
        dosageController = TextEditingController(text: dosage),
        durationController = TextEditingController(
          text: (durationDays != null && durationDays > 0)
              ? durationDays.toString()
              : '',
        );

  factory _EditableMedication.fromJson(Map<String, dynamic> rawJson) {
    final json = NotificationService.normalizeMedication(rawJson);
    final String scheduleType = (json['schedule_type'] ?? 'needs_review').toString();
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
      for (final s in NotificationService.validSlots) s: TextEditingController(text: '1'),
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
      durationDays: NotificationService.parseNullableDurationDays(json['duration_days']),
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
        : NotificationService.parseNullableDurationDays(durationController.text.trim());

    final String dosageText = dosageController.text.trim();
    final List<String> remainingUnclear = [];
    if (dosageText.isEmpty) remainingUnclear.add('dosage');
    if (finalScheduleType == 'needs_review') remainingUnclear.add('schedule');
    if (finalScheduleType == 'daily' && durationDays == null) {
      remainingUnclear.add('duration_days');
    }

    final String timeSummary = finalScheduleType == 'daily'
        ? slotDoses.keys.map((s) => slotTimes[s] ?? NotificationService.defaultSlotTimes[s]!).join(', ')
        : (finalScheduleType == 'as_needed' ? 'As Needed (SOS)' : 'Needs review');

    return {
      'id': id,
      'name': nameController.text.trim(),
      'dosage': dosageText.isNotEmpty ? dosageText : null,
      'frequency_raw': frequencyRaw,
      'frequency': finalScheduleType == 'as_needed'
          ? 'SOS (As Needed)'
          : slotDoses.entries
              .map((e) => '${NotificationService.formatSlotLabel(e.key)}: ${e.value}')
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
  File? _image;
  final ImagePicker _picker = ImagePicker();
  bool _isLoading = false;
  bool _isSaving = false;
  String? _errorMessage;
  String? _validationError;
  final List<_EditableMedication> _draftMeds = [];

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
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(detail)),
          );
        }
      }
    } catch (e) {
      final msg = 'Network error: $e';
      setState(() => _errorMessage = msg);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(msg)),
        );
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
          slotTimes: Map<String, String>.from(NotificationService.defaultSlotTimes),
          scheduleType: 'needs_review',
          mealTiming: 'any',
          unclearFields: {'dosage', 'schedule', 'duration_days'},
          warningNote: 'Select schedule slots or turn on As Needed (SOS) before saving.',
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

    for (int i = 0; i < _draftMeds.length; i++) {
      final med = _draftMeds[i];
      final medName = med.nameController.text.trim();
      if (medName.isEmpty) {
        setState(() {
          _validationError =
              'Medication ${i + 1} is missing a name. Please enter a name before saving.';
        });
        return;
      }
      if (!med.isAsNeeded && !med.hasAnySelectedSlot) {
        setState(() {
          _validationError =
              '"$medName" needs review: select at least one daily slot or turn on As Needed (SOS) before saving.';
        });
        return;
      }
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

      try {
        await NotificationService().scheduleMedicationReminders(existingMeds);
      } catch (e) {
        debugPrint('Notification scheduling failed: $e');
      }

      // Fire-and-forget cloud sync
      SyncService.syncAll();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Medications confirmed, saved, and reminders updated.'),
          ),
        );
        Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to save medications: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  InputDecoration _fieldDecoration({
    required String label,
    String? hint,
    required bool isUnclear,
  }) {
    final amber = Colors.amber[700]!;
    return InputDecoration(
      labelText: isUnclear ? '$label (Needs review)' : label,
      hintText: hint,
      isDense: true,
      border: OutlineInputBorder(
        borderSide: BorderSide(color: isUnclear ? amber : Colors.grey),
      ),
      enabledBorder: OutlineInputBorder(
        borderSide: BorderSide(
          color: isUnclear ? amber : Colors.grey.withValues(alpha: 0.5),
          width: isUnclear ? 1.8 : 1.0,
        ),
      ),
      focusedBorder: OutlineInputBorder(
        borderSide: BorderSide(
          color: isUnclear ? amber : Theme.of(context).primaryColor,
          width: 2.0,
        ),
      ),
      suffixIcon: isUnclear
          ? Icon(Icons.warning_amber_rounded, color: amber, size: 18)
          : null,
    );
  }

  Widget _buildMedicationCard(int index, _EditableMedication med, ThemeData theme) {
    final isDark = theme.brightness == Brightness.dark;
    final bool dosageUnclear =
        med.unclearFields.contains('dosage') && med.dosageController.text.trim().isEmpty;
    final bool scheduleUnclear = !med.isAsNeeded && !med.hasAnySelectedSlot;
    final bool durationUnclear = !med.isAsNeeded &&
        med.unclearFields.contains('duration_days') &&
        med.durationController.text.trim().isEmpty;
    final bool hasAmberWarning =
        dosageUnclear || scheduleUnclear || durationUnclear || (med.warningNote != null && med.warningNote!.isNotEmpty && !med.isAsNeeded);

    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: hasAmberWarning
              ? Colors.amber[700]!.withValues(alpha: 0.85)
              : Colors.transparent,
          width: hasAmberWarning ? 1.5 : 0,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.medication_rounded, color: theme.primaryColor),
                const SizedBox(width: 8),
                Text(
                  'Medication ${index + 1}',
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                ),
                if (hasAmberWarning) ...[
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: Colors.amber.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      'Needs review',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: isDark ? Colors.amber[200] : Colors.amber[900],
                      ),
                    ),
                  ),
                ],
                const Spacer(),
                IconButton(
                  icon: const Icon(Icons.delete_outline, color: Colors.redAccent),
                  tooltip: 'Remove medication',
                  onPressed: () => _removeMedication(index),
                ),
              ],
            ),
            if (med.warningNote != null && med.warningNote!.isNotEmpty && !med.isAsNeeded && !med.hasAnySelectedSlot) ...[
              const SizedBox(height: 6),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: isDark ? const Color(0xFF2A1C16) : Colors.amber[50],
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.amber[700]!.withValues(alpha: 0.5)),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.warning_amber_rounded, size: 16, color: Colors.amber[700]),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        med.warningNote!,
                        style: TextStyle(
                          fontSize: 12,
                          color: isDark ? Colors.amber[200] : Colors.amber[900],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 12),
            TextField(
              controller: med.nameController,
              onChanged: (_) => setState(() => _validationError = null),
              decoration: _fieldDecoration(
                label: 'Medicine name',
                isUnclear: med.nameController.text.trim().isEmpty,
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: med.dosageController,
                    onChanged: (_) => setState(() {}),
                    decoration: _fieldDecoration(
                      label: 'Dosage',
                      hint: 'e.g., 500 mg',
                      isUnclear: dosageUnclear,
                    ),
                  ),
                ),
                if (!med.isAsNeeded) ...[
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: med.durationController,
                      keyboardType: TextInputType.number,
                      onChanged: (_) => setState(() {}),
                      decoration: _fieldDecoration(
                        label: 'Duration (days)',
                        hint: 'Optional',
                        isUnclear: durationUnclear,
                      ),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: const Text(
                'As Needed (SOS — No auto reminders)',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
              value: med.isAsNeeded,
              onChanged: (val) {
                setState(() {
                  _validationError = null;
                  if (val) {
                    med.scheduleType = 'as_needed';
                    for (final s in NotificationService.validSlots) {
                      med.selectedSlots[s] = false;
                    }
                  } else {
                    med.scheduleType =
                        med.hasAnySelectedSlot ? 'daily' : 'needs_review';
                  }
                });
              },
            ),
            if (!med.isAsNeeded) ...[
              Row(
                children: [
                  Text(
                    'Schedule slots',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: scheduleUnclear ? Colors.amber[800] : null,
                    ),
                  ),
                  if (scheduleUnclear) ...[
                    const SizedBox(width: 6),
                    Text(
                      '— select at least 1',
                      style: TextStyle(fontSize: 12, color: Colors.amber[800]),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: NotificationService.validSlots.map((slot) {
                  final selected = med.selectedSlots[slot] == true;
                  return FilterChip(
                    label: Text(
                      '${NotificationService.formatSlotLabel(slot)} (${med.slotTimes[slot]})',
                      style: const TextStyle(fontSize: 12),
                    ),
                    selected: selected,
                    selectedColor: theme.primaryColor.withValues(alpha: 0.25),
                    onSelected: (v) {
                      setState(() {
                        _validationError = null;
                        med.selectedSlots[slot] = v;
                        med.scheduleType =
                            med.hasAnySelectedSlot ? 'daily' : 'needs_review';
                      });
                    },
                  );
                }).toList(),
              ),
              if (med.hasAnySelectedSlot) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: NotificationService.validSlots
                      .where((slot) => med.selectedSlots[slot] == true)
                      .map((slot) {
                    return SizedBox(
                      width: 140,
                      child: TextField(
                        controller: med.slotDoseControllers[slot],
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: InputDecoration(
                          labelText: '${NotificationService.formatSlotLabel(slot)} dose',
                          hintText: 'e.g., 0.5, 1',
                          isDense: true,
                          border: const OutlineInputBorder(),
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ],
            ],
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: med.mealTiming,
              decoration: InputDecoration(
                labelText: 'Meal timing',
                filled: true,
                fillColor: isDark ? const Color(0xFF1E2B3D) : Colors.grey[100],
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide.none,
                ),
                isDense: true,
              ),
              items: const [
                DropdownMenuItem(value: 'any', child: Text('Any time')),
                DropdownMenuItem(value: 'after_meal', child: Text('After meal')),
                DropdownMenuItem(value: 'before_meal', child: Text('Before meal')),
                DropdownMenuItem(value: 'with_meal', child: Text('With meal')),
              ],
              onChanged: (v) {
                if (v != null) setState(() => med.mealTiming = v);
              },
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        title: const Text('Scan Prescription'),
      ),
      body: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            24.0,
            24.0,
            24.0,
            24.0 + MediaQuery.of(context).padding.bottom,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              GestureDetector(
                onTap: () {
                  showModalBottomSheet(
                    context: context,
                    builder: (context) => SafeArea(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ListTile(
                            leading: const Icon(Icons.camera_alt),
                            title: const Text('Take Photo'),
                            onTap: () {
                              Navigator.pop(context);
                              _pickImage(ImageSource.camera);
                            },
                          ),
                          ListTile(
                            leading: const Icon(Icons.photo_library),
                            title: const Text('Choose from Gallery'),
                            onTap: () {
                              Navigator.pop(context);
                              _pickImage(ImageSource.gallery);
                            },
                          ),
                        ],
                      ),
                    ),
                  );
                },
                child: Container(
                  height: 220,
                  decoration: BoxDecoration(
                    color: isDark ? const Color(0xFF1E2B3D) : Colors.grey[200],
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: theme.primaryColor.withValues(alpha: 0.5),
                      width: 2,
                    ),
                  ),
                  child: _image == null
                      ? Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.receipt_long,
                              size: 50,
                              color: theme.primaryColor,
                            ),
                            const SizedBox(height: 16),
                            const Text(
                              'Tap to upload prescription',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                          ],
                        )
                      : ClipRRect(
                          borderRadius: BorderRadius.circular(18),
                          child: Image.file(_image!, fit: BoxFit.cover),
                        ),
                ),
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: isDark ? const Color(0xFF1E2633) : Colors.blueGrey[50],
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.privacy_tip_outlined,
                      size: 16,
                      color: isDark ? Colors.tealAccent[200] : theme.primaryColor,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Prescription images are sent to Google Gemini (Free Tier) for extraction, where Google may use or review uploaded data. Use synthetic prescriptions or crop out personal details before uploading.',
                        style: TextStyle(
                          fontSize: 12,
                          color: isDark ? Colors.grey[300] : Colors.grey[800],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              ElevatedButton(
                onPressed: _isLoading || _image == null ? null : _analyzePrescription,
                style: ElevatedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                ),
                child: _isLoading
                    ? const SizedBox(
                        height: 20,
                        width: 20,
                        child: CircularProgressIndicator(
                          color: Colors.white,
                          strokeWidth: 2,
                        ),
                      )
                    : const Text(
                        'Extract Medications',
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                      ),
              ),
              if (_errorMessage != null) ...[
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: isDark ? const Color(0xFF331111) : Colors.red[50],
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.redAccent.withValues(alpha: 0.5)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(Icons.error_outline, color: Colors.redAccent, size: 20),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _errorMessage!,
                          style: TextStyle(
                            fontSize: 13,
                            color: isDark ? Colors.red[200] : Colors.red[900],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 24),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Review Medications',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  TextButton.icon(
                    onPressed: _addManualMedication,
                    icon: const Icon(Icons.add),
                    label: const Text('Add'),
                  ),
                ],
              ),
              if (_draftMeds.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    'Extract from a prescription photo or tap Add to enter a medication manually. Nothing is saved until you confirm.',
                    style: TextStyle(
                      fontSize: 13,
                      color: isDark ? Colors.grey[400] : Colors.grey[700],
                    ),
                  ),
                )
              else ...[
                Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: isDark ? const Color(0xFF2A1C16) : Colors.amber[50],
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.info_outline_rounded, size: 18, color: Colors.orange[400]),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Please verify every medication name, dosage, timing, and duration against your physical prescription before saving.',
                          style: TextStyle(
                            fontSize: 12,
                            color: isDark ? Colors.orange[200] : Colors.orange[900],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                ...List.generate(
                  _draftMeds.length,
                  (index) => _buildMedicationCard(index, _draftMeds[index], theme),
                ),
                if (_validationError != null) ...[
                  Container(
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: isDark ? const Color(0xFF331111) : Colors.red[50],
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.redAccent),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.block, color: Colors.redAccent, size: 18),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _validationError!,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: isDark ? Colors.red[200] : Colors.red[900],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                ElevatedButton.icon(
                  onPressed: _isSaving ? null : _confirmAndSave,
                  icon: _isSaving
                      ? const SizedBox(
                          height: 18,
                          width: 18,
                          child: CircularProgressIndicator(
                            color: Colors.white,
                            strokeWidth: 2,
                          ),
                        )
                      : const Icon(Icons.check_circle_outline),
                  label: const Text(
                    'Confirm & Save',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                  style: ElevatedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: () async {
                  try {
                    final scheduled =
                        await NotificationService().scheduleTestNotification(seconds: 10);
                    final hh = scheduled.hour.toString().padLeft(2, '0');
                    final mm = scheduled.minute.toString().padLeft(2, '0');
                    final ss = scheduled.second.toString().padLeft(2, '0');
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            'Test notification scheduled for $hh:$mm:$ss (${scheduled.location.name}).',
                          ),
                        ),
                      );
                    }
                  } catch (e) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('Test notification failed: $e')),
                      );
                    }
                  }
                },
                icon: const Icon(Icons.notifications_active_outlined),
                label: const Text('Test Notification (10s)'),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
