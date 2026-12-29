import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:frontend/services/sync_service.dart';
import 'package:frontend/widgets/care_sense_toast.dart';

import 'home_screen.dart';

class ProfileEditScreen extends StatefulWidget {
  final VoidCallback? onSaved;
  final bool isFromLogin;
  final bool isEditMode;
  final Map<String, dynamic>? initialProfile;
  final WidgetBuilder? nextScreenBuilder;

  const ProfileEditScreen({
    super.key,
    this.onSaved,
    this.isFromLogin = false,
    this.isEditMode = false,
    this.initialProfile,
    this.nextScreenBuilder,
  });

  @override
  State<ProfileEditScreen> createState() => _ProfileEditScreenState();
}

class _ProfileEditScreenState extends State<ProfileEditScreen> {
  static const Color _bgWhite = Color(0xFFFAFBF7);
  static const Color _coral = Color(0xFF789575);
  static const Color _blush = Color(0xFFECEFD9);
  static const Color _navy = Color(0xFF1F2B21);
  static const Color _slate = Color(0xFF58695A);
  static const Color _mutedSlate = Color(0xFF7D8E7E);
  static const Color _border = Color(0xFFD4DAC2);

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

  final TextEditingController _phoneController = TextEditingController();

  int _currentStep = 0;
  bool _stepForward = true;
  bool _isLoading = true;
  bool _isRemoteSyncing = false;
  bool _isSaving = false;

  // Tracks custom items added in this session so they animate in smoothly.
  final Set<String> _newlyAddedItems = {};

  // Step 1 fields
  DateTime? _dateOfBirth;
  String? _biologicalSex;
  String? _bloodGroup;

  // Step 2 fields
  final List<String> _allergyOptions = List<String>.from(_defaultAllergies);
  final Set<String> _selectedAllergies = {};
  final List<String> _conditionOptions = List<String>.from(_defaultConditions);
  final Set<String> _selectedConditions = {};

  @override
  void initState() {
    super.initState();
    _loadProfileData();
  }

  @override
  void dispose() {
    _phoneController.dispose();
    super.dispose();
  }

  static const List<String> _monthNames = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];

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

  void _applyProfileMap(
    Map<String, dynamic> data, {
    required bool selectNoneWhenEmpty,
  }) {
    final dobStr = data['date_of_birth']?.toString();
    if (dobStr != null && dobStr.isNotEmpty) {
      final parsed = DateTime.tryParse(dobStr);
      if (parsed != null) _dateOfBirth = parsed;
    }

    final sexStr = data['biological_sex']?.toString();
    if (sexStr != null && sexStr.isNotEmpty) {
      _biologicalSex = sexStr;
    }

    final bloodStr = data['blood_group']?.toString();
    if (bloodStr != null && bloodStr.isNotEmpty) {
      _bloodGroup = bloodStr;
    }

    final phoneStr = data['phone_number']?.toString();
    if (phoneStr != null) {
      _phoneController.text = phoneStr;
    }

    void hydrateMultiSelect(
      dynamic rawList,
      List<String> options,
      Set<String> target,
    ) {
      target.clear();
      if (rawList is List) {
        for (final item in rawList) {
          final label = item.toString().trim();
          if (label.isEmpty || label.toLowerCase() == 'none') continue;
          if (!options.any((e) => e.toLowerCase() == label.toLowerCase())) {
            options.add(label);
          }
          final canonical = options.firstWhere(
            (e) => e.toLowerCase() == label.toLowerCase(),
            orElse: () => label,
          );
          target.add(canonical);
        }
      }
      if (target.isEmpty && selectNoneWhenEmpty) {
        target.add('None');
      }
    }

    hydrateMultiSelect(
      data['drug_allergies'],
      _allergyOptions,
      _selectedAllergies,
    );
    hydrateMultiSelect(
      data['health_conditions'],
      _conditionOptions,
      _selectedConditions,
    );
  }

  Future<void> _loadProfileData() async {
    // 1. Immediately hydrate from initialProfile or local cache (zero blank flash).
    if (widget.initialProfile != null) {
      _applyProfileMap(
        widget.initialProfile!,
        selectNoneWhenEmpty: widget.isEditMode,
      );
      if (mounted) setState(() => _isLoading = false);
    } else {
      try {
        final localData = await SyncService.loadLocalProfile();
        _applyProfileMap(localData, selectNoneWhenEmpty: widget.isEditMode);
      } catch (_) {}
      if (mounted) setState(() => _isLoading = false);
    }

    // 2. In edit mode, fetch latest record from Neon in parallel and refresh fields.
    if (widget.isEditMode) {
      if (mounted) setState(() => _isRemoteSyncing = true);
      final remote = await SyncService.fetchUserProfile();
      if (mounted) {
        setState(() {
          if (remote != null) {
            _applyProfileMap(remote, selectNoneWhenEmpty: true);
          }
          _isRemoteSyncing = false;
        });
      }
    }
  }

  void _goToStep(int step) {
    FocusScope.of(context).unfocus();
    setState(() {
      _stepForward = step >= _currentStep;
      _currentStep = step;
    });
  }

  void _handleBack() {
    if (_currentStep > 0) {
      _goToStep(_currentStep - 1);
    } else if ((widget.isEditMode || !widget.isFromLogin) &&
        Navigator.canPop(context)) {
      Navigator.pop(context);
    }
  }

  void _navigateToNext({bool savedChanges = false}) {
    if (!mounted) return;
    widget.onSaved?.call();
    if (widget.isEditMode) {
      if (savedChanges) {
        showCareSenseToast(
          context,
          'Health profile updated',
          aboveBottomNav: true,
        );
        Navigator.of(context).pop(true);
      } else {
        Navigator.of(context).pop();
      }
      return;
    }
    if (widget.isFromLogin) {
      final builder =
          widget.nextScreenBuilder ?? (_) => const HomeScreen();
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(builder: builder),
      );
    } else {
      Navigator.pop(context, savedChanges ? true : null);
    }
  }

  Future<void> _skipForNow() async {
    HapticFeedback.lightImpact();
    final existing = await SyncService.loadLocalProfile();
    await SyncService.saveLocalProfile(
      morningDoseTime: existing['morning_dose_time']?.toString() ?? '08:00',
      afternoonDoseTime: existing['afternoon_dose_time']?.toString() ?? '13:30',
      nightDoseTime: existing['night_dose_time']?.toString() ?? '21:00',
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
    final existing = await SyncService.loadLocalProfile();

    await SyncService.saveLocalProfile(
      dateOfBirth: dobIso,
      biologicalSex: _biologicalSex,
      bloodGroup: _bloodGroup,
      phoneNumber: phone,
      drugAllergies: allergies,
      healthConditions: conditions,
      morningDoseTime: existing['morning_dose_time']?.toString() ?? '08:00',
      afternoonDoseTime: existing['afternoon_dose_time']?.toString() ?? '13:30',
      nightDoseTime: existing['night_dose_time']?.toString() ?? '21:00',
      profileCompleted: true,
    );

    // Omit dose time fields so existing backend dose-time settings are preserved.
    final payload = <String, dynamic>{
      'date_of_birth': dobIso,
      'biological_sex': _biologicalSex,
      'blood_group': _bloodGroup,
      'phone_number': phone.isEmpty ? null : phone,
      'drug_allergies': allergies,
      'health_conditions': conditions,
      'profile_completed': true,
    };

    // Best-effort sync; falls back cleanly if offline or cold-starting.
    await SyncService.saveUserProfile(payload);

    if (mounted) setState(() => _isSaving = false);
    _navigateToNext(savedChanges: true);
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

  void _toggleMultiSelect(Set<String> targetSet, String value) {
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
    final added = await showDialog<String>(
      context: context,
      builder: (_) => _AddCustomItemDialog(
        title: title,
        hint: hint,
      ),
    );

    if (!mounted) return;
    if (added != null && added.isNotEmpty) {
      HapticFeedback.selectionClick();
      setState(() {
        final isNew =
            !options.any((e) => e.toLowerCase() == added.toLowerCase());
        if (isNew) {
          options.add(added);
          _newlyAddedItems.add(added.toLowerCase());
        }
        selected
          ..remove('None')
          ..add(added);
      });
    }
  }

  Widget _buildHeader() {
    final bool showBack =
        _currentStep > 0 || widget.isEditMode || !widget.isFromLogin;
    final bool showSkip = !widget.isEditMode && widget.isFromLogin;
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
                        ? _SpringyTap(
                            pressedScale: 0.90,
                            onTap: _handleBack,
                            child: const Tooltip(
                              message: 'Back',
                              child: SizedBox(
                                width: 48,
                                height: 48,
                                child: Center(
                                  child: Icon(
                                    Icons.arrow_back_rounded,
                                    color: _navy,
                                  ),
                                ),
                              ),
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                ),
                Expanded(
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 200),
                    switchInCurve: Curves.easeOutCubic,
                    switchOutCurve: Curves.easeInCubic,
                    transitionBuilder: (child, animation) {
                      final slide = Tween<Offset>(
                        begin: const Offset(0, 0.25),
                        end: Offset.zero,
                      ).animate(animation);
                      return FadeTransition(
                        opacity: animation,
                        child: SlideTransition(position: slide, child: child),
                      );
                    },
                    child: Text(
                      'Step ${_currentStep + 1} of 2',
                      key: ValueKey('step-label-$_currentStep'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: _mutedSlate,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
                SizedBox(
                  width: 84,
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: showSkip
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
                        : (_isRemoteSyncing
                            ? const Padding(
                                padding: EdgeInsets.only(right: 12),
                                child: SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: _coral,
                                  ),
                                ),
                              )
                            : const SizedBox.shrink()),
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
                child: Container(
                  height: 4,
                  margin: EdgeInsets.only(right: index == 0 ? 6 : 0),
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(
                    color: _border,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: AnimatedFractionallySizedBox(
                    duration: const Duration(milliseconds: 320),
                    curve: Curves.easeOutCubic,
                    alignment: Alignment.centerLeft,
                    widthFactor: active ? 1.0 : 0.0,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: _coral,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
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
      key: const ValueKey('profile-step-1'),
      children: [
        Expanded(
          child: SingleChildScrollView(
            physics: const BouncingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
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
                _SpringyTap(
                  pressedScale: 0.97,
                  onTap: _pickDateOfBirth,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    curve: Curves.easeOutCubic,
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
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 220),
                            switchInCurve: Curves.easeOutCubic,
                            switchOutCurve: Curves.easeInCubic,
                            layoutBuilder: (currentChild, previousChildren) {
                              return Stack(
                                alignment: Alignment.centerLeft,
                                children: [
                                  ...previousChildren,
                                  ?currentChild,
                                ],
                              );
                            },
                            transitionBuilder: (child, animation) {
                              final scale = Tween<double>(
                                begin: 0.92,
                                end: 1.0,
                              ).animate(
                                CurvedAnimation(
                                  parent: animation,
                                  curve: Curves.easeOutBack,
                                ),
                              );
                              return FadeTransition(
                                opacity: animation,
                                child: ScaleTransition(
                                  scale: scale,
                                  alignment: Alignment.centerLeft,
                                  child: child,
                                ),
                              );
                            },
                            child: Text(
                              dobText ?? 'Select date of birth',
                              key: ValueKey(dobText ?? 'dob-placeholder'),
                              style: TextStyle(
                                color: dobText != null ? _navy : _mutedSlate,
                                fontSize: 14.5,
                                fontWeight: dobText != null
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                              ),
                            ),
                          ),
                        ),
                        AnimatedSwitcher(
                          duration: const Duration(milliseconds: 220),
                          switchInCurve: Curves.easeOutCubic,
                          switchOutCurve: Curves.easeInCubic,
                          transitionBuilder: (child, animation) {
                            final scale = Tween<double>(
                              begin: 0.92,
                              end: 1.0,
                            ).animate(
                              CurvedAnimation(
                                parent: animation,
                                curve: Curves.easeOutBack,
                              ),
                            );
                            return FadeTransition(
                              opacity: animation,
                              child: ScaleTransition(scale: scale, child: child),
                            );
                          },
                          child: age != null
                              ? Container(
                                  key: ValueKey('age-$age'),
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
                                )
                              : const SizedBox.shrink(key: ValueKey('age-none')),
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
                        child: _SpringyTap(
                          pressedScale: 0.94,
                          onTap: () => setState(() => _biologicalSex = sex),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 200),
                            curve: Curves.easeOutCubic,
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
                      pressedScale: 0.92,
                      onTap: () {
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
    Widget buildAnimatedChip(
      String item,
      Set<String> selectedSet,
    ) {
      final chip = _SelectablePillChip(
        label: item,
        selected: selectedSet.contains(item),
        pressedScale: 0.93,
        onTap: () => _toggleMultiSelect(selectedSet, item),
      );
      if (_newlyAddedItems.contains(item.toLowerCase())) {
        return _AnimatedChipEntrance(
          key: ValueKey('custom-chip-${item.toLowerCase()}'),
          child: chip,
        );
      }
      return chip;
    }

    return Column(
      key: const ValueKey('profile-step-2'),
      children: [
        Expanded(
          child: SingleChildScrollView(
            physics: const BouncingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Health background',
                  style: TextStyle(
                    color: _navy,
                    fontSize: 26,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.4,
                  ),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Helps CareSense flag drug interactions and tailor AI insights.',
                  style: TextStyle(color: _mutedSlate, fontSize: 14.5),
                ),
                const SizedBox(height: 28),

                // Drug Allergies
                const _SectionLabel('Drug allergies'),
                const SizedBox(height: 10),
                AnimatedSize(
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  alignment: Alignment.topLeft,
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ..._allergyOptions.map(
                        (item) => buildAnimatedChip(item, _selectedAllergies),
                      ),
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
                ),
                const SizedBox(height: 26),

                // Health Conditions
                const _SectionLabel('Health conditions'),
                const SizedBox(height: 10),
                AnimatedSize(
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  alignment: Alignment.topLeft,
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ..._conditionOptions.map(
                        (item) => buildAnimatedChip(item, _selectedConditions),
                      ),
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
              label: widget.isEditMode ? 'Save Changes' : 'Save & Continue',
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
                      child: AnimatedSwitcher(
                        duration: const Duration(milliseconds: 280),
                        switchInCurve: Curves.easeOutCubic,
                        switchOutCurve: Curves.easeInCubic,
                        transitionBuilder: (child, animation) {
                          return AnimatedBuilder(
                            animation: animation,
                            builder: (context, innerChild) {
                              final isEntering =
                                  innerChild?.key ==
                                  ValueKey('profile-step-${_currentStep + 1}');
                              final double beginX = isEntering
                                  ? (_stepForward ? 0.14 : -0.14)
                                  : (_stepForward ? -0.14 : 0.14);
                              final double dx =
                                  (1.0 - animation.value) * beginX;
                              return FadeTransition(
                                opacity: animation,
                                child: FractionalTranslation(
                                  translation: Offset(dx, 0),
                                  child: innerChild,
                                ),
                              );
                            },
                            child: child,
                          );
                        },
                        child: _currentStep == 0
                            ? _buildStep1()
                            : _buildStep2(),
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
            color: Color(0xFF1F2B21),
            fontSize: 14.5,
            fontWeight: FontWeight.w700,
          ),
        ),
        if (optional) ...[
          const SizedBox(width: 6),
          const Text(
            '(Optional)',
            style: TextStyle(
              color: Color(0xFF58695A),
              fontSize: 12.5,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ],
    );
  }
}

class _SpringyTap extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final double pressedScale;

  const _SpringyTap({
    required this.child,
    required this.onTap,
    this.pressedScale = 0.94,
  });

  @override
  State<_SpringyTap> createState() => _SpringyTapState();
}

class _SpringyTapState extends State<_SpringyTap> {
  bool _pressed = false;

  void _handleTapDown(TapDownDetails _) {
    if (widget.onTap == null) return;
    setState(() => _pressed = true);
  }

  void _handleTapUp(TapUpDetails _) {
    if (_pressed) setState(() => _pressed = false);
  }

  void _handleTapCancel() {
    if (_pressed) setState(() => _pressed = false);
  }

  void _handleTap() {
    final onTap = widget.onTap;
    if (onTap == null) return;
    HapticFeedback.selectionClick();
    onTap();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: widget.onTap == null ? null : _handleTapDown,
      onTapUp: widget.onTap == null ? null : _handleTapUp,
      onTapCancel: widget.onTap == null ? null : _handleTapCancel,
      onTap: widget.onTap == null ? null : _handleTap,
      child: AnimatedScale(
        scale: _pressed ? widget.pressedScale : 1.0,
        duration: Duration(milliseconds: _pressed ? 90 : 280),
        curve: _pressed ? Curves.easeOutCubic : Curves.easeOutBack,
        child: widget.child,
      ),
    );
  }
}

class _AnimatedChipEntrance extends StatelessWidget {
  final Widget child;

  const _AnimatedChipEntrance({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0.0, end: 1.0),
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeOutBack,
      builder: (context, value, child) {
        final opacity = value.clamp(0.0, 1.0);
        return Opacity(
          opacity: opacity,
          child: Transform.scale(
            scale: 0.85 + (0.15 * value),
            child: child,
          ),
        );
      },
      child: child,
    );
  }
}

class _SelectablePillChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final double pressedScale;

  const _SelectablePillChip({
    required this.label,
    required this.selected,
    required this.onTap,
    this.pressedScale = 0.93,
  });

  @override
  Widget build(BuildContext context) {
    return _SpringyTap(
      pressedScale: pressedScale,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: selected ? const Color(0xFFECEFD9) : const Color(0xFFFAFBF7),
          borderRadius: BorderRadius.circular(24),
          border: Border.all(
            color: selected
                ? const Color(0xFF4D6B4B)
                : const Color(0xFFD4DAC2),
            width: selected ? 1.4 : 1.0,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected
                ? const Color(0xFF1F2B21)
                : const Color(0xFF58695A),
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
    return _SpringyTap(
      pressedScale: 0.93,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: const Color(0xFFFFFFFF),
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: const Color(0xFF789575)),
        ),
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.add_rounded, size: 16, color: Color(0xFF4D6B4B)),
            SizedBox(width: 4),
            Text(
              'Add custom',
              style: TextStyle(
                color: Color(0xFF4D6B4B),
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

/// Dedicated stateful dialog so [TextEditingController] is disposed only
/// after the pop route transition finishes (prevents `_dependents.isEmpty`).
class _AddCustomItemDialog extends StatefulWidget {
  final String title;
  final String hint;

  const _AddCustomItemDialog({
    required this.title,
    required this.hint,
  });

  @override
  State<_AddCustomItemDialog> createState() => _AddCustomItemDialogState();
}

class _AddCustomItemDialogState extends State<_AddCustomItemDialog> {
  final TextEditingController _controller = TextEditingController();
  String? _errorText;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String _emptyErrorMessage() {
    final lower = widget.title.toLowerCase();
    if (lower.contains('allergy')) return 'Please enter a drug allergy';
    if (lower.contains('condition')) return 'Please enter a health condition';
    return 'Please enter a name before adding';
  }

  void _submit() {
    final trimmed = _controller.text.trim();
    if (trimmed.isEmpty) {
      HapticFeedback.lightImpact();
      setState(() => _errorText = _emptyErrorMessage());
      return;
    }
    Navigator.of(context).pop(trimmed);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: const Color(0xFFFAFBF7),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      title: Text(
        widget.title,
        style: const TextStyle(
          color: Color(0xFF1F2B21),
          fontSize: 18,
          fontWeight: FontWeight.w800,
        ),
      ),
      content: TextField(
        controller: _controller,
        autofocus: true,
        textCapitalization: TextCapitalization.words,
        style: const TextStyle(color: Color(0xFF1F2B21), fontSize: 14.5),
        onChanged: (value) {
          if (_errorText != null && value.trim().isNotEmpty) {
            setState(() => _errorText = null);
          }
        },
        decoration: InputDecoration(
          hintText: widget.hint,
          hintStyle: const TextStyle(color: Color(0xFF7D8E7E), fontSize: 13.5),
          errorText: _errorText,
          errorStyle: const TextStyle(color: Color(0xFFB84A4A), fontSize: 12),
          filled: true,
          fillColor: const Color(0xFFFFFFFF),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: const BorderSide(color: Color(0xFFD4DAC2)),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: const BorderSide(color: Color(0xFFD4DAC2)),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: const BorderSide(color: Color(0xFF789575), width: 1.5),
          ),
          errorBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: const BorderSide(color: Color(0xFFB84A4A)),
          ),
          focusedErrorBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: const BorderSide(color: Color(0xFFB84A4A), width: 1.5),
          ),
        ),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text(
            'Cancel',
            style: TextStyle(color: Color(0xFF58695A)),
          ),
        ),
        ElevatedButton(
          onPressed: _submit,
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFF1F2B21),
            foregroundColor: const Color(0xFFFAFBF7),
            disabledBackgroundColor: const Color(0xFFD4DAC2),
            disabledForegroundColor: const Color(0xFF7D8E7E),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
          child: const Text(
            'Add',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
      ],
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
    final bool isDisabled = widget.isLoading;
    final Color bgColor = isDisabled
        ? const Color(0xFFD4DAC2)
        : (_pressed ? const Color(0xFF2D3D30) : const Color(0xFF1F2B21));
    final Color fgColor =
        isDisabled ? const Color(0xFF7D8E7E) : const Color(0xFFFAFBF7);

    return GestureDetector(
      onTapDown: isDisabled ? null : (_) => setState(() => _pressed = true),
      onTapUp: isDisabled ? null : (_) => setState(() => _pressed = false),
      onTapCancel: () => setState(() => _pressed = false),
      onTap: isDisabled
          ? null
          : () {
              HapticFeedback.mediumImpact();
              widget.onPressed();
            },
      child: AnimatedScale(
        scale: _pressed ? 0.97 : 1.0,
        duration: Duration(milliseconds: _pressed ? 90 : 280),
        curve: _pressed ? Curves.easeOutCubic : Curves.easeOutBack,
        child: Container(
          width: double.infinity,
          height: 52,
          decoration: BoxDecoration(
            color: bgColor,
            borderRadius: BorderRadius.circular(14),
            boxShadow: isDisabled
                ? const []
                : [
                    BoxShadow(
                      color: const Color(0xFF1F2B21).withValues(alpha: 0.18),
                      blurRadius: 14,
                      offset: const Offset(0, 6),
                    ),
                  ],
          ),
          alignment: Alignment.center,
          child: widget.isLoading
              ? const SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                    color: Color(0xFF7D8E7E),
                    strokeWidth: 2.4,
                  ),
                )
              : Text(
                  widget.label,
                  style: TextStyle(
                    color: fgColor,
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
