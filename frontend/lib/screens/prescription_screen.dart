import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:http/http.dart' as http;
import 'dart:convert';
import 'dart:io';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:frontend/services/notification_service.dart';
import 'package:frontend/core/api_constants.dart';

class PrescriptionScreen extends StatefulWidget {
  const PrescriptionScreen({super.key});

  @override
  State<PrescriptionScreen> createState() => _PrescriptionScreenState();
}

class _PrescriptionScreenState extends State<PrescriptionScreen> {
  File? _image;
  final ImagePicker _picker = ImagePicker();
  bool _isLoading = false;
  List<dynamic> _extractedMeds = [];

  Future<void> _pickImage(ImageSource source) async {
    final picked = await _picker.pickImage(source: source);
    if (picked != null) {
      setState(() {
        _image = File(picked.path);
        _extractedMeds = [];
      });
    }
  }

  Future<void> _analyzePrescription() async {
    if (_image == null) return;
    
    setState(() => _isLoading = true);
    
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
        final meds = data['medicines'] ?? [];
        
        setState(() {
          _extractedMeds = meds;
        });

        final prefs = await SharedPreferences.getInstance();
        final String existingMedsJson = prefs.getString('saved_medications') ?? '[]';
        final List<dynamic> existingMeds = jsonDecode(existingMedsJson);
        
        final now = DateTime.now().toIso8601String();
        for (var med in meds) {
          med['start_date'] = now;
        }
        
        existingMeds.addAll(meds);
        await prefs.setString('saved_medications', jsonEncode(existingMeds));

        final String existingPrescriptionsJson = prefs.getString('saved_prescriptions') ?? '[]';
        final List<dynamic> existingPrescriptions = jsonDecode(existingPrescriptionsJson);
        existingPrescriptions.add({
          'date': now,
          'imagePath': _image!.path,
          'medicines': meds,
        });
        await prefs.setString('saved_prescriptions', jsonEncode(existingPrescriptions));

        try {
          await NotificationService().scheduleMedicationReminders(existingMeds);
        } catch (e) {
          debugPrint('Notification scheduling failed (likely due to R8 minification): $e');
        }

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Medications extracted and saved successfully!')),
          );
          Navigator.pop(context);
        }

      } else {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Server Error: ${response.statusCode}')),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Network Error: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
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
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24.0),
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
                height: 250,
                decoration: BoxDecoration(
                  color: isDark ? const Color(0xFF1E2B3D) : Colors.grey[200],
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: theme.primaryColor.withOpacity(0.5), width: 2),
                ),
                child: _image == null
                    ? Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.receipt_long, size: 50, color: theme.primaryColor),
                          const SizedBox(height: 16),
                          const Text('Tap to upload prescription', style: TextStyle(fontWeight: FontWeight.bold)),
                        ],
                      )
                    : ClipRRect(
                        borderRadius: BorderRadius.circular(18),
                        child: Image.file(_image!, fit: BoxFit.cover),
                      ),
              ),
            ),
            const SizedBox(height: 24),
            ElevatedButton(
              onPressed: _isLoading || _image == null ? null : _analyzePrescription,
              style: ElevatedButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 16),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              ),
              child: _isLoading
                  ? const CircularProgressIndicator(color: Colors.white)
                  : const Text('Extract Medications', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            ),
            const SizedBox(height: 32),
            if (_extractedMeds.isNotEmpty) ...[
              const Text('Extracted Medications:', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              const SizedBox(height: 16),
              ..._extractedMeds.map((med) => Card(
                margin: const EdgeInsets.only(bottom: 12),
                child: ListTile(
                  leading: const Icon(Icons.medication),
                  title: Text(med['name'] ?? 'Unknown', style: const TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: Text('Dosage: ${med['dosage']} • Freq: ${med['frequency']}'),
                ),
              )),
            ],
          ],
        ),
      ),
    );
  }
}