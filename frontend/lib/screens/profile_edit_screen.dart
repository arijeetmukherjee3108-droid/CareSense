import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:frontend/services/sync_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'home_screen.dart';

class ProfileEditScreen extends StatefulWidget {
  final VoidCallback onSaved;
  final bool isFromLogin;
  final WidgetBuilder? nextScreenBuilder;

  const ProfileEditScreen({
    super.key,
    required this.onSaved,
    this.isFromLogin = false,
    this.nextScreenBuilder,
  });

  @override
  State<ProfileEditScreen> createState() => _ProfileEditScreenState();
}

class _ProfileEditScreenState extends State<ProfileEditScreen> {
  static const Color _bgWhite = Color(0xFFFFFFFF);
  static const Color _coral = Color(0xFFE11D48);
  static const Color _blush = Color(0xFFFFF1F2);
  static const Color _navy = Color(0xFF0F172A);
  static const Color _slate = Color(0xFF475569);
  static const Color _mutedSlate = Color(0xFF64748B);
  static const Color _border = Color(0xFFE2E8F0);

  static const List<String> _sexOptions = ['Male', 'Female', 'Other'];
  static const List<String> _bloodGroups = [
    'A+',
    'A-',
    'B+',
    'B-',
    'O+',
    'O-',
    'AB+',
    'AB-',
  ];
  static const List<String> _defaultAllergies = [
    'None',
    'Penicillin',
    'Sulfa drugs',
    'Aspirin / NSAIDs',
    'Cephalosporins',
  ];
  static const List<String> _defaultConditions = [
    'None',
    'Diabetes',
    'Hypertension',
    'Asthma',
    'Thyroid',
    'Eczema / Skin sensitivity',
  ];

  final PageController _pageController = PageController();
  final TextEditingController _phoneController = TextEditingController();

  int _currentStep = 0;
  bool _isLoading = true;
  bool _isSaving = false;

  // Step 1 fields
  DateTime? _dateOfBirth;
  String? _biologicalSex;
  String? _bloodGroup;

  // Step 2 fields
  final List<String> _allergyOptions = List<String>.from(_defaultAllergies);
  final Set<String> _selectedAllergies = {};
  final List<String> _conditionOptions = List<String>.from(_defaultConditions);
  final Set<String> _selectedConditions = {};

  TimeOfDay _morningTime = const TimeOfDay(hour: 8, minute: 0);
  TimeOfDay _afternoonTime = const TimeOfDay(hour: 13, minute: 30);
  TimeOfDay _nightTime = const TimeOfDay(hour: 21, minute: 0);

  @override
  void initState() {
    super.initState();
    _loadProfileData();
  }

  @override
  void dispose() {
    _pageController.dispose();
    _phoneController.dispose();
    super.dispose();
  }

  TimeOfDay _parseTimeOfDay(String? raw, TimeOfDay fallback) {
    if (raw == null || !raw.contains(':')) return fallback;
    final parts = raw.split(':');
    final h = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (h == null || m == null || h < 0 || h > 23 || m < 0 || m > 59) {
      return fallback;
    }
    return TimeOfDay(hour: h, minute: m);
  }

  String _formatTime24(TimeOfDay t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  static const List<String> _monthNames = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];

  String _formatTime12(TimeOfDay t) {
    final hour12 = t.hourOfPeriod == 0 ? 12 : t.hourOfPeriod;
    final period = t.period == DayPeriod.am ? 'AM' : 'PM';
    return '${hour12.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')} $period';
  }

  String _formatDateIso(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  String _formatDateDisplay(DateTime d) =>
      '${_monthNames[d.month - 1]} ${d.day}, ${d.year}';

  int _calculateAge(DateTime dob) {
    final now = DateTime.now();
    int age = now.year - dob.year;
    if (now.month < dob.month ||
        (now.month == dob.month && now.day < dob.day)) {
      age--;
    }
    return age < 0 ? 0 : age;
  }

  Future<void> _loadProfileData() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final dobStr = prefs.getString('user_dob');
      if (dobStr != null && dobStr.isNotEmpty) {
        _dateOfBirth = DateTime.tryParse(dobStr);
      }
      _biologicalSex = prefs.getString('user_sex');
      _bloodGroup = prefs.getString('user_blood_group');
      _phoneController.text = prefs.getString('user_phone') ?? '';

      final allergiesJson = prefs.getString('user_drug_allergies');
      if (allergiesJson != null) {
        final decoded = jsonDecode(allergiesJson);
        if (decoded is List) {
          for (final item in decoded) {
            final label = item.toString().trim();
            if (label.isEmpty) continue;
            if (!_allergyOptions.contains(label)) _allergyOptions.add(label);
            _selectedAllergies.add(label);
          }
        }
      }

      final conditionsJson = prefs.getString('user_health_conditions');
      if (conditionsJson != null) {
        final decoded = jsonDecode(conditionsJson);
        if (decoded is List) {
          for (final item in decoded) {
            final label = item.toString().trim();
            if (label.isEmpty) continue;
            if (!_conditionOptions.contains(label)) _conditionOptions.add(label);
            _selectedConditions.add(label);
          }
        }
      }

      _morningTime = _parseTimeOfDay(
        prefs.getString('morning_dose_time'),
        _morningTime,
      );
      _afternoonTime = _parseTimeOfDay(
        prefs.getString('afternoon_dose_time'),
        _afternoonTime,
      );
      _nightTime = _parseTimeOfDay(
        prefs.getString('night_dose_time'),
        _nightTime,
      );
    } catch (_) {}

    if (mounted) {
      setState(() => _isLoading = false);
    }
  }

  void _goToStep(int step) {
    FocusScope.of(context).unfocus();
    setState(() => _currentStep = step);
    _pageController.animateToPage(
      step,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
    );
  }

  void _handleBack() {
    if (_currentStep > 0) {
      _goToStep(_currentStep - 1);
    } else if (!widget.isFromLogin && Navigator.canPop(context)) {
      Navigator.pop(context);
    }
  }

  void _navigateToNext() {
    if (!mounted) return;
    widget.onSaved();
    if (widget.isFromLogin) {
      final builder =
          widget.nextScreenBuilder ?? (_) => const HomeScreen();
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(builder: builder),
      );
    } else {
      Navigator.pop(context);
    }
  }

  Future<void> _skipForNow() async {
    HapticFeedback.lightImpact();
    await SyncService.saveLocalProfile(
      morningDoseTime: _formatTime24(_morningTime),
      afternoonDoseTime: _formatTime24(_afternoonTime),
      nightDoseTime: _formatTime24(_nightTime),
      profileCompleted: true,
    );
    unawaited(SyncService.saveUserProfile({'profile_completed': true}));
    _navigateToNext();
  }

  Future<void> _saveAndContinue() async {
    if (_isSaving) return;
    setState(() => _isSaving = true);

    final dobIso = _dateOfBirth != null ? _formatDateIso(_dateOfBirth!) : null;
    final phone = _phoneController.text.trim();
    final allergies = _selectedAllergies
        .where((e) => e.toLowerCase() != 'none')
        .toList();
    final conditions = _selectedConditions
        .where((e) => e.toLowerCase() != 'none')
        .toList();
    final morningStr = _formatTime24(_morningTime);
    final afternoonStr = _formatTime24(_afternoonTime);
    final nightStr = _formatTime24(_nightTime);

    await SyncService.saveLocalProfile(
      dateOfBirth: dobIso,
      biologicalSex: _biologicalSex,
      bloodGroup: _bloodGroup,
      phoneNumber: phone,
      drugAllergies: allergies,
      healthConditions: conditions,
      morningDoseTime: morningStr,
      afternoonDoseTime: afternoonStr,
      nightDoseTime: nightStr,
      profileCompleted: true,
    );

    final payload = <String, dynamic>{
      'date_of_birth': dobIso,
      'biological_sex': _biologicalSex,
      'blood_group': _bloodGroup,
      'phone_number': phone.isEmpty ? null : phone,
      'drug_allergies': allergies,
      'health_conditions': conditions,
      'morning_dose_time': morningStr,
      'afternoon_dose_time': afternoonStr,
      'night_dose_time': nightStr,
      'profile_completed': true,
    };

    // Best-effort sync; falls back cleanly if offline or cold-starting.
    await SyncService.saveUserProfile(payload);

    if (mounted) setState(() => _isSaving = false);
    _navigateToNext();
  }

  Future<void> _pickDateOfBirth() async {
    final now = DateTime.now();
    final initial = _dateOfBirth ?? DateTime(now.year - 25, now.month, now.day);
    final picked = await showDatePicker(
      context: context,
      initialDate: initial.isAfter(now) ? now : initial,
      firstDate: DateTime(1920, 1, 1),
      lastDate: now,
      builder: (context, child) {
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: const ColorScheme.light(
              primary: _coral,
              onPrimary: Colors.white,
              surface: _bgWhite,
              onSurface: _navy,
            ),
          ),
          child: child!,
        );
      },
    );
    if (picked != null && mounted) {
      HapticFeedback.selectionClick();
      setState(() => _dateOfBirth = picked);
    }
  }

  Future<void> _pickDoseTime({
    required TimeOfDay current,
    required ValueChanged<TimeOfDay> onSelected,
  }) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: current,
      builder: (context, child) {
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: const ColorScheme.light(
              primary: _coral,
              onPrimary: Colors.white,
              surface: _bgWhite,
              onSurface: _navy,
            ),
          ),
          child: child!,
        );
      },
    );
    if (picked != null && mounted) {
      HapticFeedback.selectionClick();
      setState(() => onSelected(picked));
    }
  }

  void _toggleMultiSelect(Set<String> targetSet, String value) {
    HapticFeedback.selectionClick();
    setState(() {
      if (value == 'None') {
        if (targetSet.contains('None')) {
          targetSet.remove('None');
        } else {
          targetSet
            ..clear()
            ..add('None');
        }
      } else {
        targetSet.remove('None');
        if (targetSet.contains(value)) {
          targetSet.remove(value);
        } else {
          targetSet.add(value);
        }
      }
    });
  }

  Future<void> _showAddCustomDialog({
    required String title,
    required String hint,
    required List<String> options,
    required Set<String> selected,
  }) async {
    final controller = TextEditingController();
    final added = await showDialog<String>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: _bgWhite,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: Text(
          title,
          style: const TextStyle(
            color: _navy,
            fontSize: 18,
            fontWeight: FontWeight.w800,
          ),
        ),
        content: TextField(
          controller: controller,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          style: const TextStyle(color: _navy, fontSize: 14.5),
          decoration: InputDecoration(
            hintText: hint,
            hintStyle: const TextStyle(color: _mutedSlate, fontSize: 13.5),
            filled: true,
            fillColor: _bgWhite,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: const BorderSide(color: _border),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: const BorderSide(color: _border),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: const BorderSide(color: _coral, width: 1.5),
            ),
          ),
          onSubmitted: (val) => Navigator.pop(dialogCtx, val.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx),
            child: const Text('Cancel', style: TextStyle(color: _mutedSlate)),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(dialogCtx, controller.text.trim()),
            style: ElevatedButton.styleFrom(
              backgroundColor: _coral,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            child: const Text('Add'),
          ),
        ],
      ),
    );
    controller.dispose();

    if (added != null && added.isNotEmpty && mounted) {
      HapticFeedback.selectionClick();
      setState(() {
        if (!options.any((e) => e.toLowerCase() == added.toLowerCase())) {
          options.add(added);
        }
        selected
          ..remove('None')
          ..add(added);
      });
    }
  }

  Widget _buildHeader() {
    final bool showBack = _currentStep > 0 || !widget.isFromLogin;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: Column(
        children: [
          SizedBox(
            height: 44,
            child: Row(
              children: [
                SizedBox(
                  width: 84,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: showBack
                        ? IconButton(
                            onPressed: _handleBack,
                            icon: const Icon(
                              Icons.arrow_back_rounded,
                              color: _navy,
                            ),
                            tooltip: 'Back',
                          )
                        : const SizedBox.shrink(),
                  ),
                ),
                Expanded(
                  child: Text(
                    'Step ${_currentStep + 1} of 2',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: _mutedSlate,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                SizedBox(
                  width: 84,
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: widget.isFromLogin
                        ? TextButton(
                            onPressed: _isSaving ? null : _skipForNow,
                            style: TextButton.styleFrom(
                              foregroundColor: _mutedSlate,
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 4),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            child: const Text(
                              'Skip for now',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: List.generate(2, (index) {
              final active = index <= _currentStep;
              return Expanded(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 280),
                  curve: Curves.easeOutCubic,
                  height: 4,
                  margin: EdgeInsets.only(right: index == 0 ? 6 : 0),
                  decoration: BoxDecoration(
                    color: active ? _coral : _border,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              );
            }),
          ),
        ],
      ),
    );
  }

  Widget _buildStep1() {
    final dobText = _dateOfBirth != null ? _formatDateDisplay(_dateOfBirth!) : null;
    final age = _dateOfBirth != null ? _calculateAge(_dateOfBirth!) : null;

    return Column(
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Tell us about you',
                  style: TextStyle(
                    color: _navy,
                    fontSize: 26,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.4,
                  ),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Helps personalize your AI health insights.',
                  style: TextStyle(color: _mutedSlate, fontSize: 14.5),
                ),
                const SizedBox(height: 28),

                // Date of Birth
                const _SectionLabel('Date of birth'),
                const SizedBox(height: 8),
                InkWell(
                  onTap: _pickDateOfBirth,
                  borderRadius: BorderRadius.circular(14),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 14,
                    ),
                    decoration: BoxDecoration(
                      color: _bgWhite,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: _dateOfBirth != null ? _coral : _border,
                        width: _dateOfBirth != null ? 1.4 : 1.0,
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.calendar_today_rounded,
                          size: 19,
                          color: _dateOfBirth != null ? _coral : _mutedSlate,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            dobText ?? 'Select date of birth',
                            style: TextStyle(
                              color: dobText != null ? _navy : _mutedSlate,
                              fontSize: 14.5,
                              fontWeight: dobText != null
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                            ),
                          ),
                        ),
                        if (age != null)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: _blush,
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Text(
                              '$age yrs',
                              style: const TextStyle(
                                color: _coral,
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 24),

                // Biological Sex
                const _SectionLabel('Biological sex'),
                const SizedBox(height: 10),
                Row(
                  children: _sexOptions.map((sex) {
                    final selected = _biologicalSex == sex;
                    return Expanded(
                      child: Padding(
                        padding: EdgeInsets.only(
                          right: sex == _sexOptions.last ? 0 : 10,
                        ),
                        child: GestureDetector(
                          onTap: () {
                            HapticFeedback.selectionClick();
                            setState(() => _biologicalSex = sex);
                          },
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 180),
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            decoration: BoxDecoration(
                              color: selected ? _blush : _bgWhite,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: selected ? _coral : _border,
                                width: selected ? 1.5 : 1.0,
                              ),
                            ),
                            child: Text(
                              sex,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: selected ? _coral : _slate,
                                fontSize: 14,
                                fontWeight: selected
                                    ? FontWeight.w700
                                    : FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 24),

                // Blood Group (Optional)
                const _SectionLabel('Blood group', optional: true),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: _bloodGroups.map((group) {
                    final selected = _bloodGroup == group;
                    return _SelectablePillChip(
                      label: group,
                      selected: selected,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        setState(() {
                          _bloodGroup = selected ? null : group;
                        });
                      },
                    );
                  }).toList(),
                ),
                const SizedBox(height: 24),

                // Mobile Number (Optional)
                const _SectionLabel('Mobile number', optional: true),
                const SizedBox(height: 8),
                TextField(
                  controller: _phoneController,
                  keyboardType: TextInputType.phone,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(10),
                  ],
                  style: const TextStyle(color: _navy, fontSize: 14.5),
                  decoration: InputDecoration(
                    hintText: '10-digit mobile number',
                    hintStyle: const TextStyle(
                      color: _mutedSlate,
                      fontSize: 14,
                    ),
                    prefixIcon: Container(
                      width: 60,
                      alignment: Alignment.center,
                      margin: const EdgeInsets.only(right: 6),
                      decoration: const BoxDecoration(
                        border: Border(right: BorderSide(color: _border)),
                      ),
                      child: const Text(
                        '+91',
                        style: TextStyle(
                          color: _navy,
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    filled: true,
                    fillColor: _bgWhite,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 14,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: _border),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: _border),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: _coral, width: 1.5),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 10, 24, 16),
            child: _TactileCoralButton(
              label: 'Next',
              isLoading: false,
              onPressed: () => _goToStep(1),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildStep2() {
    return Column(
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Health & daily routine',
                  style: TextStyle(
                    color: _navy,
                    fontSize: 26,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.4,
                  ),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Flags allergy conflicts and sets your default reminder times.',
                  style: TextStyle(color: _mutedSlate, fontSize: 14.5),
                ),
                const SizedBox(height: 28),

                // Drug Allergies
                const _SectionLabel('Drug allergies'),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    ..._allergyOptions.map((item) {
                      return _SelectablePillChip(
                        label: item,
                        selected: _selectedAllergies.contains(item),
                        onTap: () =>
                            _toggleMultiSelect(_selectedAllergies, item),
                      );
                    }),
                    _AddCustomChip(
                      onTap: () => _showAddCustomDialog(
                        title: 'Add drug allergy',
                        hint: 'e.g., Ibuprofen',
                        options: _allergyOptions,
                        selected: _selectedAllergies,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 26),

                // Health Conditions
                const _SectionLabel('Health conditions'),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    ..._conditionOptions.map((item) {
                      return _SelectablePillChip(
                        label: item,
                        selected: _selectedConditions.contains(item),
                        onTap: () =>
                            _toggleMultiSelect(_selectedConditions, item),
                      );
                    }),
                    _AddCustomChip(
                      onTap: () => _showAddCustomDialog(
                        title: 'Add health condition',
                        hint: 'e.g., Migraine',
                        options: _conditionOptions,
                        selected: _selectedConditions,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 26),

                // Default Dose Times
                const _SectionLabel('Default dose times'),
                const SizedBox(height: 10),
                _DoseTimeCard(
                  icon: Icons.wb_sunny_outlined,
                  label: 'Morning',
                  timeText: _formatTime12(_morningTime),
                  onTap: () => _pickDoseTime(
                    current: _morningTime,
                    onSelected: (t) => _morningTime = t,
                  ),
                ),
                const SizedBox(height: 10),
                _DoseTimeCard(
                  icon: Icons.light_mode_outlined,
                  label: 'Afternoon',
                  timeText: _formatTime12(_afternoonTime),
                  onTap: () => _pickDoseTime(
                    current: _afternoonTime,
                    onSelected: (t) => _afternoonTime = t,
                  ),
                ),
                const SizedBox(height: 10),
                _DoseTimeCard(
                  icon: Icons.nights_stay_outlined,
                  label: 'Night',
                  timeText: _formatTime12(_nightTime),
                  onTap: () => _pickDoseTime(
                    current: _nightTime,
                    onSelected: (t) => _nightTime = t,
                  ),
                ),
              ],
            ),
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 10, 24, 16),
            child: _TactileCoralButton(
              label: 'Save & Continue',
              isLoading: _isSaving,
              onPressed: _saveAndContinue,
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.dark,
        statusBarBrightness: Brightness.light,
      ),
      child: Scaffold(
        backgroundColor: _bgWhite,
        body: SafeArea(
          bottom: false,
          child: _isLoading
              ? const Center(
                  child: CircularProgressIndicator(color: _coral),
                )
              : Column(
                  children: [
                    _buildHeader(),
                    Expanded(
                      child: PageView(
                        controller: _pageController,
                        physics: const NeverScrollableScrollPhysics(),
                        children: [
                          _buildStep1(),
                          _buildStep2(),
                        ],
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  final String text;
  final bool optional;

  const _SectionLabel(this.text, {this.optional = false});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Text(
          text,
          style: const TextStyle(
            color: Color(0xFF0F172A),
            fontSize: 14.5,
            fontWeight: FontWeight.w700,
          ),
        ),
        if (optional) ...[
          const SizedBox(width: 6),
          const Text(
            '(Optional)',
            style: TextStyle(
              color: Color(0xFF64748B),
              fontSize: 12.5,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ],
    );
  }
}

class _SelectablePillChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _SelectablePillChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: selected ? const Color(0xFFFFF1F2) : const Color(0xFFFFFFFF),
          borderRadius: BorderRadius.circular(24),
          border: Border.all(
            color: selected
                ? const Color(0xFFE11D48)
                : const Color(0xFFE2E8F0),
            width: selected ? 1.4 : 1.0,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected
                ? const Color(0xFFE11D48)
                : const Color(0xFF475569),
            fontSize: 13.5,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ),
    );
  }
}

class _AddCustomChip extends StatelessWidget {
  final VoidCallback onTap;

  const _AddCustomChip({required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: const Color(0xFFF8FAFC),
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: const Color(0xFFCBD5E1)),
        ),
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.add_rounded, size: 16, color: Color(0xFF0F172A)),
            SizedBox(width: 4),
            Text(
              'Add custom',
              style: TextStyle(
                color: Color(0xFF0F172A),
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DoseTimeCard extends StatelessWidget {
  final IconData icon;
  final String label;
  final String timeText;
  final VoidCallback onTap;

  const _DoseTimeCard({
    required this.icon,
    required this.label,
    required this.timeText,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: const Color(0xFFFFFFFF),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0xFFE2E8F0)),
        ),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: const Color(0xFFFFF1F2),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(icon, size: 20, color: const Color(0xFFE11D48)),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                label,
                style: const TextStyle(
                  color: Color(0xFF0F172A),
                  fontSize: 14.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: const Color(0xFFF8FAFC),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: const Color(0xFFE2E8F0)),
              ),
              child: Text(
                timeText,
                style: const TextStyle(
                  color: Color(0xFF0F172A),
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TactileCoralButton extends StatefulWidget {
  final String label;
  final bool isLoading;
  final VoidCallback onPressed;

  const _TactileCoralButton({
    required this.label,
    required this.isLoading,
    required this.onPressed,
  });

  @override
  State<_TactileCoralButton> createState() => _TactileCoralButtonState();
}

class _TactileCoralButtonState extends State<_TactileCoralButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTapDown: widget.isLoading ? null : (_) => setState(() => _pressed = true),
      onTapUp: widget.isLoading ? null : (_) => setState(() => _pressed = false),
      onTapCancel: () => setState(() => _pressed = false),
      onTap: widget.isLoading
          ? null
          : () {
              HapticFeedback.lightImpact();
              widget.onPressed();
            },
      child: AnimatedScale(
        scale: _pressed ? 0.98 : 1.0,
        duration: const Duration(milliseconds: 100),
        curve: Curves.easeOutCubic,
        child: Container(
          width: double.infinity,
          height: 52,
          decoration: BoxDecoration(
            color: const Color(0xFFE11D48),
            borderRadius: BorderRadius.circular(14),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFFE11D48).withValues(alpha: 0.24),
                blurRadius: 12,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          alignment: Alignment.center,
          child: widget.isLoading
              ? const SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                    color: Colors.white,
                    strokeWidth: 2.4,
                  ),
                )
              : Text(
                  widget.label,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.1,
                  ),
                ),
        ),
      ),
    );
  }
}
