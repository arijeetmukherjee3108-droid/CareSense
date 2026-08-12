import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:convert';
import 'dart:io';
import 'package:image_picker/image_picker.dart';
import 'home_screen.dart';

class ProfileEditScreen extends StatefulWidget {
  final VoidCallback onSaved;
  final bool isFromLogin;
  const ProfileEditScreen({super.key, required this.onSaved, this.isFromLogin = false});

  @override
  State<ProfileEditScreen> createState() => _ProfileEditScreenState();
}

class _ProfileEditScreenState extends State<ProfileEditScreen> {
  final _phoneController = TextEditingController();
  final _otherDiseaseController = TextEditingController();
  final List<String> _diseases = [
    'None',
    'Melanocytic Nevus (nv)',
    'Melanoma (mel)',
    'Benign Keratosis-like Lesion (bkl)',
    'Basal Cell Carcinoma (bcc)',
    'Actinic Keratoses (akiec)',
    'Vascular Lesion (vasc)',
    'Dermatofibroma (df)',
    'Other'
  ];
  
  String? _selectedDisease;
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadProfileData();
  }

  Future<void> _loadProfileData() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _phoneController.text = prefs.getString('user_phone') ?? '';
      _selectedDisease = prefs.getString('user_prior_disease');
      if (_selectedDisease != null && !_diseases.contains(_selectedDisease)) {
        _otherDiseaseController.text = _selectedDisease!;
        _selectedDisease = 'Other';
      }
      _isLoading = false;
    });
  }

  Future<void> _saveProfile() async {
    if (_phoneController.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Please enter your mobile number')));
      return;
    }
    if (_selectedDisease == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Please select a prior skin condition or None')));
      return;
    }
    if (_selectedDisease == 'Other' && _otherDiseaseController.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Please specify the other disease')));
      return;
    }
    
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('user_phone', _phoneController.text.trim());
    
    String finalDisease = _selectedDisease == 'Other' ? _otherDiseaseController.text.trim() : _selectedDisease!;
    await prefs.setString('user_prior_disease', finalDisease);
    
    if (widget.isFromLogin) {
      await prefs.setBool('is_onboarded', true);
    }
    
    widget.onSaved();
    if (mounted) {
      if (widget.isFromLogin) {
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(builder: (context) => const HomeScreen()),
        );
      } else {
        Navigator.pop(context);
      }
    }
  }

  Future<void> _pickMedicalForm() async {
    final picker = ImagePicker();
    final pickedFile = await picker.pickImage(source: ImageSource.gallery);
    if (pickedFile != null) {
      final prefs = await SharedPreferences.getInstance();
      final reportsStr = prefs.getString('user_medical_reports');
      List<String> reports = [];
      if (reportsStr != null) {
        final List<dynamic> decoded = jsonDecode(reportsStr);
        reports = decoded.map((e) => e.toString()).toList();
      }
      reports.add(pickedFile.path);
      await prefs.setString('user_medical_reports', jsonEncode(reports));
      
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Medical form uploaded successfully to Medical History!')),
        );
      }
    }
  }

  @override
  void dispose() {
    _phoneController.dispose();
    _otherDiseaseController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.isFromLogin ? 'Complete Profile' : 'Edit Profile'),
        automaticallyImplyLeading: !widget.isFromLogin,
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Mobile Number', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            const SizedBox(height: 8),
            TextField(
              controller: _phoneController,
              keyboardType: TextInputType.phone,
              decoration: InputDecoration(
                hintText: 'Enter your mobile number',
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                prefixIcon: const Icon(Icons.phone),
              ),
            ),
            const SizedBox(height: 24),
            
            const Text('Prior Skin Diseases (HAM10000)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              value: _selectedDisease,
              hint: const Text('Select a prior condition'),
              isExpanded: true,
              decoration: InputDecoration(
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                prefixIcon: const Icon(Icons.healing),
              ),
              items: _diseases.map((disease) {
                return DropdownMenuItem<String>(
                  value: disease,
                  child: Text(disease, style: const TextStyle(fontSize: 14)),
                );
              }).toList(),
              onChanged: (val) {
                setState(() {
                  _selectedDisease = val;
                });
              },
            ),
            if (_selectedDisease == 'Other') ...[
              const SizedBox(height: 12),
              TextField(
                controller: _otherDiseaseController,
                decoration: InputDecoration(
                  hintText: 'Please specify the disease',
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
              ),
            ],
            const SizedBox(height: 32),
            
            const Text('Previous Medical Forms', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Theme.of(context).primaryColor.withOpacity(0.05),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Theme.of(context).primaryColor.withOpacity(0.2)),
              ),
              child: Column(
                children: [
                  const Icon(Icons.description_outlined, size: 40, color: Colors.grey),
                  const SizedBox(height: 12),
                  const Text(
                    'Upload any previous medical forms or reports. They will be added to your Medical History.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 14, color: Colors.grey),
                  ),
                  const SizedBox(height: 16),
                  ElevatedButton.icon(
                    onPressed: _pickMedicalForm,
                    icon: const Icon(Icons.upload_file),
                    label: const Text('Upload Form'),
                    style: ElevatedButton.styleFrom(
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                  ),
                ],
              ),
            ),
            
            const SizedBox(height: 48),
            SizedBox(
              width: double.infinity,
              height: 50,
              child: ElevatedButton(
                onPressed: _saveProfile,
                style: ElevatedButton.styleFrom(
                  backgroundColor: Theme.of(context).primaryColor,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                child: Text(widget.isFromLogin ? 'Save & Continue' : 'Save Changes', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
