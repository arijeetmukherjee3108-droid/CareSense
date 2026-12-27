import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:http/http.dart' as http;
import 'package:frontend/services/history_service.dart';
import 'dart:convert';
import 'dart:io';
import 'package:frontend/core/api_constants.dart';
import 'history_screen.dart';
import 'result_screen.dart';

class ScreeningScreen extends StatefulWidget {
  const ScreeningScreen({super.key});

  @override
  State<ScreeningScreen> createState() => _ScreeningScreenState();
}

class _ScreeningScreenState extends State<ScreeningScreen> {
  File? _image;
  final ImagePicker _picker = ImagePicker();
  bool _isLoading = false;
  String _localization = 'abdomen';
  double _age = 30.0;
  String _gender = 'Male';
  
  final List<String> _genders = ['Male', 'Female', 'Others'];

  final List<String> _localizations = [
    'abdomen', 'back', 'chest', 'ear', 'face', 'foot', 
    'genital', 'hand', 'lower extremity', 'neck', 'scalp', 'trunk', 'upper extremity', 'unknown'
  ];

  Future<void> _pickImage(ImageSource source) async {
    final picked = await _picker.pickImage(source: source);
    if (picked != null) {
      setState(() => _image = File(picked.path));
    }
  }

  Future<void> _analyzeImage() async {
    if (_image == null) return;
    
    setState(() => _isLoading = true);
    
    try {
      final uri = Uri.parse(ApiConstants.predictEndpoint);
      
      final request = http.MultipartRequest('POST', uri)
        ..headers['X-Pinggy-No-Screen'] = 'true'
        ..headers['User-Agent'] = 'CareSenseApp/1.0'
        ..fields['localization'] = _localization
        ..fields['age'] = _age.toInt().toString()
        ..fields['sex'] = _gender.toLowerCase()
        ..files.add(await http.MultipartFile.fromPath('file', _image!.path));
        
      final response = await request.send();
      final respStr = await response.stream.bytesToString();
      
      if (response.statusCode == 200) {
        final data = jsonDecode(respStr);
        
        await HistoryService.saveResult({
          'date': DateTime.now().toIso8601String(),
          'localization': _localization,
          'prediction': data['prediction'],
          'confidence': data['confidence'],
          'riskTier': data['risk_tier'],
          'age': _age.toInt(),
          'gender': _gender,
          'message': data['message'],
          'heatmapBase64': data['heatmap_base64'],
          'imagePath': _image!.path,
        });
        
        if (!mounted) return;
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(
            builder: (context) => ResultScreen(
              prediction: data['prediction'],
              confidence: data['confidence'],
              riskTier: data['risk_tier'],
              message: data['message'],
              heatmapBase64: data['heatmap_base64'],
            ),
          ),
        );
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
        title: const Text('New Screening'),
        actions: [
          IconButton(
            icon: const Icon(Icons.history_rounded),
            tooltip: 'Recent Screenings',
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (context) => const HistoryScreen()),
              );
            },
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              margin: const EdgeInsets.only(bottom: 16),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: isDark ? const Color(0xFF2D2210) : Colors.amber[50],
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.amber[700]!.withValues(alpha: 0.6)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.science_outlined, size: 18, color: Colors.amber[700]),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Experimental — Trained on HAM10000 dermoscopic images, not validated for standard phone photos. For educational use only.',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: isDark ? Colors.amber[200] : Colors.amber[900],
                      ),
                    ),
                  ),
                ],
              ),
            ),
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
                          Icon(Icons.add_a_photo, size: 50, color: theme.primaryColor),
                          const SizedBox(height: 16),
                          const Text('Tap to upload lesion photo', style: TextStyle(fontWeight: FontWeight.bold)),
                        ],
                      )
                    : ClipRRect(
                        borderRadius: BorderRadius.circular(18),
                        child: Image.file(_image!, fit: BoxFit.cover),
                      ),
              ),
            ),
            const SizedBox(height: 32),
            Text('Age: ${_age.toInt()}', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            Slider(
              value: _age,
              min: 0,
              max: 100,
              divisions: 100,
              label: _age.toInt().toString(),
              activeColor: theme.primaryColor,
              onChanged: (val) {
                setState(() => _age = val);
              },
            ),
            const SizedBox(height: 24),
            const Text('Gender', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            Row(
              children: _genders.map((g) => Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4.0),
                  child: ChoiceChip(
                    label: Center(child: Text(g)),
                    selected: _gender == g,
                    selectedColor: theme.primaryColor,
                    backgroundColor: isDark ? const Color(0xFF1E2B3D) : Colors.grey[200],
                    labelStyle: TextStyle(
                      color: _gender == g ? Colors.white : (isDark ? Colors.white : Colors.black),
                    ),
                    onSelected: (selected) {
                      if (selected) setState(() => _gender = g);
                    },
                  ),
                ),
              )).toList(),
            ),
            const SizedBox(height: 32),
            const Text('Body Location', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              decoration: BoxDecoration(
                color: theme.cardTheme.color,
                borderRadius: BorderRadius.circular(16),
              ),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  value: _localization,
                  isExpanded: true,
                  dropdownColor: theme.cardTheme.color,
                  items: _localizations.map((loc) {
                    return DropdownMenuItem(
                      value: loc,
                      child: Text(loc.substring(0, 1).toUpperCase() + loc.substring(1)),
                    );
                  }).toList(),
                  onChanged: (val) {
                    if (val != null) setState(() => _localization = val);
                  },
                ),
              ),
            ),
            const SizedBox(height: 24),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: isDark ? const Color(0xFF2A1C16) : Colors.amber[50],
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.info_outline_rounded, size: 18, color: Colors.orange[400]),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'For informational and screening support only—not a medical diagnosis. Consult a qualified doctor.',
                      style: TextStyle(
                        fontSize: 12,
                        color: isDark ? Colors.orange[200] : Colors.orange[900],
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            ElevatedButton(
              onPressed: _isLoading || _image == null ? null : _analyzeImage,
              style: ElevatedButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 16),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              ),
              child: _isLoading
                  ? const CircularProgressIndicator(color: Colors.white)
                  : const Text('Analyze Image', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );
  }
}