import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:frontend/core/api_constants.dart';
import 'package:frontend/services/notification_service.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _EditableMedication {
  final TextEditingController nameController;
  final TextEditingController dosageController;
  final TextEditingController durationController;
  bool morning;
  bool afternoon;
  bool night;
  String mealTiming;
  String purpose;

  _EditableMedication({
    required String name,
    required String dosage,
    required int durationDays,
    required this.morning,
    required this.afternoon,
    required this.night,
    this.mealTiming = 'After meal',
    this.purpose = 'Extracted via OCR — please verify',
  })  : nameController = TextEditingController(text: name),
        dosageController = TextEditingController(text: dosage),
        durationController = TextEditingController(
          text: durationDays > 0 ? durationDays.toString() : '',
        );

  factory _EditableMedication.fromJson(Map<String, dynamic> json) {
    bool morning = false;
    bool afternoon = false;
    bool night = false;
    String mealTiming = 'After meal';

    final rawSchedules = json['schedules'];
    if (rawSchedules is List && rawSchedules.isNotEmpty) {
      for (final s in rawSchedules) {
        if (s is Map) {
          final int hour = s['hour'] is int
              ? s['hour'] as int
              : int.tryParse('${s['hour']}') ?? 9;
          if (hour < 12) {
            morning = true;
          } else if (hour < 17) {
            afternoon = true;
          } else {
            night = true;
          }
          final inst = (s['instruction'] ?? '').toString().toLowerCase();
          if (inst.contains('before')) {
            mealTiming = 'Before meal';
          }
        }
      }
    } else {
      morning = true;
    }

    final int duration = json['duration_days'] is int
        ? json['duration_days'] as int
        : int.tryParse('${json['duration_days']}') ?? 0;

    return _EditableMedication(
      name: (json['name'] ?? '').toString(),
      dosage: (json['dosage'] ?? '').toString(),
      durationDays: duration,
      morning: morning,
      afternoon: afternoon,
      night: night,
      mealTiming: mealTiming,
      purpose: (json['purpose'] ?? 'Extracted via OCR — please verify').toString(),
    );
  }

  Map<String, dynamic> toJson(String startDateIso) {
    final List<Map<String, dynamic>> schedules = [];
    final String prefix = mealTiming == 'Before meal' ? 'Before' : 'After';

    if (morning) {
      schedules.add({
        'time': '09:00 AM',
        'hour': 9,
        'minute': 0,
        'instruction': '$prefix breakfast',
      });
    }
    if (afternoon) {
      schedules.add({
        'time': '02:00 PM',
        'hour': 14,
        'minute': 0,
        'instruction': '$prefix lunch',
      });
    }
    if (night) {
      schedules.add({
        'time': '08:00 PM',
        'hour': 20,
        'minute': 0,
        'instruction': '$prefix dinner',
      });
    }

    final String shorthand =
        '${morning ? 1 : 0}-${afternoon ? 1 : 0}-${night ? 1 : 0}';
    final int durationDays = int.tryParse(durationController.text.trim()) ?? 0;

    return {
      'name': nameController.text.trim(),
      'dosage': dosageController.text.trim(),
      'frequency': '$shorthand ($mealTiming)',
      'time': schedules.map((s) => s['time']).join(', '),
      'schedules': schedules,
      'reminderEnabled': schedules.isNotEmpty,
      'duration_days': durationDays < 0 ? 0 : durationDays,
      'start_date': startDateIso,
      'purpose': purpose,
    };
  }

  void dispose() {
    nameController.dispose();
    dosageController.dispose();
    durationController.dispose();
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
      _draftMeds.add(
        _EditableMedication(
          name: '',
          dosage: '',
          durationDays: 5,
          morning: true,
          afternoon: false,
          night: false,
          purpose: 'Added manually',
        ),
      );
    });
  }

  void _removeMedication(int index) {
    setState(() {
      _draftMeds[index].dispose();
      _draftMeds.removeAt(index);
    });
  }

  Future<void> _confirmAndSave() async {
    if (_draftMeds.isEmpty) return;

    for (final med in _draftMeds) {
      if (med.nameController.text.trim().isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Please enter a name for every medication before saving.'),
          ),
        );
        return;
      }
      if (!med.morning && !med.afternoon && !med.night) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Please select at least one time slot for ${med.nameController.text.trim()}.',
            ),
          ),
        );
        return;
      }
    }

    setState(() => _isSaving = true);

    try {
      final now = DateTime.now().toIso8601String();
      final confirmedMeds = _draftMeds.map((m) => m.toJson(now)).toList();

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
        'date': now,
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

  Widget _buildMedicationCard(int index, _EditableMedication med, ThemeData theme) {
    final isDark = theme.brightness == Brightness.dark;
    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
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
                const Spacer(),
                IconButton(
                  icon: const Icon(Icons.delete_outline, color: Colors.redAccent),
                  tooltip: 'Remove medication',
                  onPressed: () => _removeMedication(index),
                ),
              ],
            ),
            const SizedBox(height: 8),
            TextField(
              controller: med.nameController,
              decoration: const InputDecoration(
                labelText: 'Medicine name',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: med.dosageController,
                    decoration: const InputDecoration(
                      labelText: 'Dosage (e.g., 500 mg)',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: med.durationController,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Duration (days)',
                      hintText: '0 = ongoing',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            const Text(
              'Schedule slots',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              children: [
                FilterChip(
                  label: const Text('Morning'),
                  selected: med.morning,
                  selectedColor: theme.primaryColor.withOpacity(0.25),
                  onSelected: (v) => setState(() => med.morning = v),
                ),
                FilterChip(
                  label: const Text('Afternoon'),
                  selected: med.afternoon,
                  selectedColor: theme.primaryColor.withOpacity(0.25),
                  onSelected: (v) => setState(() => med.afternoon = v),
                ),
                FilterChip(
                  label: const Text('Night'),
                  selected: med.night,
                  selectedColor: theme.primaryColor.withOpacity(0.25),
                  onSelected: (v) => setState(() => med.night = v),
                ),
              ],
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              value: med.mealTiming,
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
                DropdownMenuItem(value: 'After meal', child: Text('After meal')),
                DropdownMenuItem(value: 'Before meal', child: Text('Before meal')),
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
                    color: theme.primaryColor.withOpacity(0.5),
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
            const SizedBox(height: 20),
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
                  border: Border.all(color: Colors.redAccent.withOpacity(0.5)),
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
              const SizedBox(height: 8),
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
