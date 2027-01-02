import 'dart:async';
import 'dart:convert';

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
  bool _hasUserEdited = false;

  bool get _isDark => Theme.of(context).brightness == Brightness.dark;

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
    bool preserveExistingWhenEmpty = false,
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
    if (phoneStr != null && phoneStr.isNotEmpty) {
      _phoneController.text = phoneStr;
    } else if (phoneStr != null && !preserveExistingWhenEmpty) {
      _phoneController.text = phoneStr;
    }

    List<String> parseStringList(dynamic rawList) {
      if (rawList is List) {
        return rawList
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty && e.toLowerCase() != 'none')
            .toList();
      }
      if (rawList is String && rawList.trim().isNotEmpty) {
        final trimmed = rawList.trim();
        try {
          final decoded = jsonDecode(trimmed);
          if (decoded is List) {
            return decoded
                .map((e) => e.toString().trim())
                .where((e) => e.isNotEmpty && e.toLowerCase() != 'none')
                .toList();
          }
        } catch (_) {}
        return trimmed
            .split(',')
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty && e.toLowerCase() != 'none')
            .toList();
      }
      return const [];
    }

    void hydrateMultiSelect(
      dynamic rawList,
      List<String> options,
      Set<String> target,
    ) {
      final parsed = parseStringList(rawList);
      if (parsed.isEmpty &&
          preserveExistingWhenEmpty &&
          target.any((e) => e.toLowerCase() != 'none')) {
        target.remove('None');
        return;
      }

      target.clear();
      for (final label in parsed) {
        if (!options.any((e) => e.toLowerCase() == label.toLowerCase())) {
          options.add(label);
        }
        final canonical = options.firstWhere(
          (e) => e.toLowerCase() == label.toLowerCase(),
          orElse: () => label,
        );
        target.add(canonical);
      }
      if (target.isNotEmpty) {
        target.remove('None');
      } else if (selectNoneWhenEmpty) {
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

    // 2. Fetch latest record from backend in edit mode without wiping local
    // selections or in-progress user edits.
    if (widget.isEditMode) {
      if (mounted) setState(() => _isRemoteSyncing = true);
      final remote = await SyncService.fetchUserProfile();
      if (mounted) {
        setState(() {
          if (remote != null && !_hasUserEdited) {
            _applyProfileMap(
              remote,
              selectNoneWhenEmpty: true,
              preserveExistingWhenEmpty: true,
            );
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
    final isDark = _isDark;
    final initial = _dateOfBirth ?? DateTime(now.year - 25, now.month, now.day);
    final picked = await showDatePicker(
      context: context,
      initialDate: initial.isAfter(now) ? now : initial,
      firstDate: DateTime(1920, 1, 1),
      lastDate: now,
      builder: (context, child) {
        if (isDark) {
          return Theme(
            data: ThemeData.dark(useMaterial3: true).copyWith(
              colorScheme: const ColorScheme.dark(
                primary: Color(0xFF2EB872),
                onPrimary: Color(0xFF121215),
                surface: Color(0xFF1C1D22),
                onSurface: Color(0xFFF4F5F8),
              ),
              dialogTheme: const DialogThemeData(
                backgroundColor: Color(0xFF1C1D22),
              ),
            ),
            child: child!,
          );
        }
        return Theme(
          data: ThemeData.light(useMaterial3: true).copyWith(
            colorScheme: const ColorScheme.light(
              primary: Color(0xFF1F8A50),
              onPrimary: Color(0xFFFFFFFF),
              surface: Color(0xFFFFFFFF),
              onSurface: Color(0xFF181A20),
            ),
            dialogTheme: const DialogThemeData(
              backgroundColor: Color(0xFFFFFFFF),
            ),
          ),
          child: child!,
        );
      },
    );
    if (picked != null && mounted) {
      HapticFeedback.selectionClick();
      setState(() {
        _hasUserEdited = true;
        _dateOfBirth = picked;
      });
    }
  }

  void _toggleMultiSelect(Set<String> targetSet, String value) {
    setState(() {
      _hasUserEdited = true;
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
        _hasUserEdited = true;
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
    final isDark = _isDark;
    final bool showBack =
        _currentStep > 0 || widget.isEditMode || !widget.isFromLogin;
    final bool showSkip = !widget.isEditMode && widget.isFromLogin;
    final backColor =
        isDark ? const Color(0xFFF4F5F8) : const Color(0xFF181A20);
    final stepTextColor =
        isDark ? const Color(0xFF7E808E) : const Color(0xFF787A84);
    final pillActive =
        isDark ? const Color(0xFFF2F3F7) : const Color(0xFF18241D);
    final pillCompleted =
        isDark ? const Color(0xFF2EB872) : const Color(0xFF2D6A4F);
    final pillInactive =
        isDark ? const Color(0xFF2A2C36) : const Color(0xFFDFDDD3);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: SizedBox(
        height: 44,
        child: Row(
          children: [
            SizedBox(
              width: 92,
              child: Align(
                alignment: Alignment.centerLeft,
                child: showBack
                    ? _SpringyTap(
                        pressedScale: 0.90,
                        onTap: _handleBack,
                        child: Tooltip(
                          message: 'Back',
                          child: SizedBox(
                            width: 48,
                            height: 48,
                            child: Center(
                              child: Icon(
                                Icons.arrow_back_rounded,
                                color: backColor,
                              ),
                            ),
                          ),
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            ),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: List.generate(2, (index) {
                      final isCurrent = index == _currentStep;
                      final isCompleted = index < _currentStep;
                      final pillColor = isCurrent
                          ? pillActive
                          : (isCompleted ? pillCompleted : pillInactive);
                      return AnimatedContainer(
                        duration: const Duration(milliseconds: 260),
                        curve: Curves.easeOutCubic,
                        width: 32,
                        height: 4,
                        margin: EdgeInsets.only(right: index == 0 ? 6 : 0),
                        decoration: BoxDecoration(
                          color: pillColor,
                          borderRadius: BorderRadius.circular(999),
                        ),
                      );
                    }),
                  ),
                  const SizedBox(height: 6),
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 200),
                    child: Text(
                      'Step ${_currentStep + 1} of 2',
                      key: ValueKey('step-label-$_currentStep'),
                      style: TextStyle(
                        color: stepTextColor,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                        height: 1.0,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(
              width: 92,
              child: Align(
                alignment: Alignment.centerRight,
                child: showSkip
                    ? TextButton(
                        onPressed: _isSaving ? null : _skipForNow,
                        style: TextButton.styleFrom(
                          foregroundColor: stepTextColor,
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: const FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            'Skip for now',
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      )
                    : (_isRemoteSyncing
                        ? Padding(
                            padding: const EdgeInsets.only(right: 12),
                            child: SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: pillCompleted,
                              ),
                            ),
                          )
                        : const SizedBox.shrink()),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStep1() {
    final isDark = _isDark;
    final dobText = _dateOfBirth != null ? _formatDateDisplay(_dateOfBirth!) : null;
    final age = _dateOfBirth != null ? _calculateAge(_dateOfBirth!) : null;
    final headingColor =
        isDark ? const Color(0xFFFFFFFF) : const Color(0xFF14161B);
    final subColor =
        isDark ? const Color(0xFF9A9AA6) : const Color(0xFF6C6E78);
    final inputBg =
        isDark ? const Color(0xFF1E2029) : const Color(0xFFFFFFFF);
    final inputBorder =
        isDark ? const Color(0xFF2B2E3B) : const Color(0xFFE4E2D8);
    final focusBorder =
        isDark ? const Color(0xFF4ADE80) : const Color(0xFF1F6E43);
    final placeholderColor =
        isDark ? const Color(0xFF6C6E7C) : const Color(0xFF8A8C96);
    final ageBg =
        isDark ? const Color(0xFF252730) : const Color(0xFFECEFD9);
    final ageFg =
        isDark ? const Color(0xFFD4D6E0) : const Color(0xFF1F6E43);
    final segTrackBg =
        isDark ? const Color(0xFF1E2029) : const Color(0xFFECEFD9);
    final segSelectedBg =
        isDark ? const Color(0xFFF2F3F7) : const Color(0xFFFFFFFF);
    final segSelectedFg =
        isDark ? const Color(0xFF121215) : const Color(0xFF18241D);
    final segUnselectedFg =
        isDark ? const Color(0xFF9A9CA8) : const Color(0xFF58695A);
    final bloodSelectedBg =
        isDark ? const Color(0xFF173325) : const Color(0xFFE6F0EA);
    final bloodSelectedFg =
        isDark ? const Color(0xFF4ADE80) : const Color(0xFF1F6E43);
    final bloodUnselectedBorder =
        isDark ? inputBorder : const Color(0xFFE4E2D8);
    final bloodUnselectedFg =
        isDark ? const Color(0xFFA6A8B5) : const Color(0xFF444750);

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
                Text(
                  'Tell us about you',
                  style: TextStyle(
                    color: headingColor,
                    fontSize: 26,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.4,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Helps personalize your AI health insights.',
                  style: TextStyle(color: subColor, fontSize: 14.5),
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
                    height: 54,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    decoration: BoxDecoration(
                      color: inputBg,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: inputBorder, width: 1.0),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.calendar_today_rounded,
                          size: 19,
                          color: isDark
                              ? const Color(0xFF9A9AA6)
                              : const Color(0xFF6C6E78),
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
                                color: dobText != null
                                    ? headingColor
                                    : placeholderColor,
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
                                    color: ageBg,
                                    borderRadius: BorderRadius.circular(20),
                                  ),
                                  child: Text(
                                    '$age yrs',
                                    style: TextStyle(
                                      color: ageFg,
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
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

                // Biological Sex (unified segmented control)
                const _SectionLabel('Biological sex'),
                const SizedBox(height: 10),
                Container(
                  height: 48,
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: segTrackBg,
                    borderRadius: BorderRadius.circular(14),
                    border: isDark
                        ? Border.all(color: const Color(0xFF262832))
                        : null,
                  ),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final selectedIdx = _sexOptions.indexOf(
                        _biologicalSex ?? '',
                      );
                      final segWidth =
                          constraints.maxWidth / _sexOptions.length;
                      return Stack(
                        children: [
                          if (selectedIdx >= 0)
                            AnimatedPositioned(
                              duration: const Duration(milliseconds: 220),
                              curve: Curves.easeOutCubic,
                              left: selectedIdx * segWidth,
                              top: 0,
                              bottom: 0,
                              width: segWidth,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: segSelectedBg,
                                  borderRadius: BorderRadius.circular(10),
                                  boxShadow: isDark
                                      ? null
                                      : const [
                                          BoxShadow(
                                            color: Color(0x16000000),
                                            blurRadius: 8,
                                            offset: Offset(0, 2),
                                          ),
                                        ],
                                ),
                              ),
                            ),
                          Row(
                            children: _sexOptions.map((sex) {
                              final selected = _biologicalSex == sex;
                              return Expanded(
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () {
                                    HapticFeedback.selectionClick();
                                    setState(() {
                                      _hasUserEdited = true;
                                      _biologicalSex = sex;
                                    });
                                  },
                                  child: Center(
                                    child: AnimatedDefaultTextStyle(
                                      duration:
                                          const Duration(milliseconds: 180),
                                      style: TextStyle(
                                        color: selected
                                            ? segSelectedFg
                                            : segUnselectedFg,
                                        fontSize: 14,
                                        fontWeight: selected
                                            ? FontWeight.w700
                                            : FontWeight.w500,
                                      ),
                                      child: Text(sex),
                                    ),
                                  ),
                                ),
                              );
                            }).toList(),
                          ),
                        ],
                      );
                    },
                  ),
                ),
                const SizedBox(height: 24),

                // Blood Group (symmetric 4x2 grid)
                const _SectionLabel('Blood group', optional: true),
                const SizedBox(height: 10),
                Column(
                  children: [
                    for (int row = 0; row < 2; row++) ...[
                      if (row > 0) const SizedBox(height: 10),
                      Row(
                        children: [
                          for (int col = 0; col < 4; col++) ...[
                            if (col > 0) const SizedBox(width: 10),
                            Expanded(
                              child: Builder(
                                builder: (_) {
                                  final group = _bloodGroups[row * 4 + col];
                                  final selected = _bloodGroup == group;
                                  return _SpringyTap(
                                    pressedScale: 0.93,
                                    onTap: () {
                                      setState(() {
                                        _hasUserEdited = true;
                                        _bloodGroup = selected ? null : group;
                                      });
                                    },
                                    child: AnimatedContainer(
                                      duration:
                                          const Duration(milliseconds: 180),
                                      curve: Curves.easeOutCubic,
                                      height: 44,
                                      alignment: Alignment.center,
                                      decoration: BoxDecoration(
                                        color: selected
                                            ? bloodSelectedBg
                                            : inputBg,
                                        borderRadius: BorderRadius.circular(12),
                                        border: selected
                                            ? Border.all(
                                                color: isDark
                                                    ? const Color(0xFF4ADE80)
                                                    : const Color(0xFF1F6E43),
                                                width: 1.2,
                                              )
                                            : Border.all(
                                                color: bloodUnselectedBorder,
                                                width: 1.0,
                                              ),
                                      ),
                                      child: Text(
                                        group,
                                        style: TextStyle(
                                          color: selected
                                              ? bloodSelectedFg
                                              : bloodUnselectedFg,
                                          fontSize: 13.5,
                                          fontWeight: selected
                                              ? (isDark
                                                  ? FontWeight.w700
                                                  : FontWeight.w600)
                                              : FontWeight.w500,
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 24),

                // Mobile Number (Optional)
                const _SectionLabel('Mobile number', optional: true),
                const SizedBox(height: 8),
                TextField(
                  controller: _phoneController,
                  onChanged: (_) => _hasUserEdited = true,
                  keyboardType: TextInputType.phone,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(10),
                  ],
                  style: TextStyle(color: headingColor, fontSize: 14.5),
                  decoration: InputDecoration(
                    hintText: 'Enter mobile number',
                    hintStyle: TextStyle(
                      color: placeholderColor,
                      fontSize: 14,
                    ),
                    prefixIcon: Container(
                      width: 60,
                      alignment: Alignment.center,
                      margin: const EdgeInsets.only(right: 6),
                      decoration: BoxDecoration(
                        border: Border(right: BorderSide(color: inputBorder)),
                      ),
                      child: Text(
                        '+91',
                        style: TextStyle(
                          color: isDark
                              ? const Color(0xFFF4F5F8)
                              : const Color(0xFF181A20),
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    filled: true,
                    fillColor: inputBg,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 16,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: inputBorder),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: inputBorder),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(
                        color: focusBorder,
                        width: 1.2,
                      ),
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
    final isDark = _isDark;
    final headingColor =
        isDark ? const Color(0xFFFFFFFF) : const Color(0xFF14161B);
    final subColor =
        isDark ? const Color(0xFF9A9AA6) : const Color(0xFF6C6E78);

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
                Text(
                  'Health background',
                  style: TextStyle(
                    color: headingColor,
                    fontSize: 26,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.4,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Helps CareSense flag drug interactions and tailor AI insights.',
                  style: TextStyle(color: subColor, fontSize: 14.5),
                ),
                const SizedBox(height: 28),

                // Drug Allergies
                _SectionLabel(
                  'Drug allergies',
                  trailing: () {
                    final count = _selectedAllergies
                        .where((e) => e.toLowerCase() != 'none')
                        .length;
                    return count > 0 ? '$count selected' : null;
                  }(),
                ),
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
                _SectionLabel(
                  'Health conditions',
                  trailing: () {
                    final count = _selectedConditions
                        .where((e) => e.toLowerCase() != 'none')
                        .length;
                    return count > 0 ? '$count selected' : null;
                  }(),
                ),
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
    final isDark = _isDark;
    final overlayStyle = isDark
        ? const SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: Brightness.light,
            statusBarBrightness: Brightness.dark,
            systemNavigationBarColor: Color(0xFF121215),
            systemNavigationBarIconBrightness: Brightness.light,
            systemNavigationBarDividerColor: Colors.transparent,
            systemNavigationBarContrastEnforced: false,
          )
        : const SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: Brightness.dark,
            statusBarBrightness: Brightness.light,
            systemNavigationBarColor: Color(0xFFE5E8CE),
            systemNavigationBarIconBrightness: Brightness.dark,
            systemNavigationBarDividerColor: Colors.transparent,
            systemNavigationBarContrastEnforced: false,
          );
    SystemChrome.setSystemUIOverlayStyle(overlayStyle);

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlayStyle,
      child: Scaffold(
        backgroundColor:
            isDark ? const Color(0xFF121215) : const Color(0xFFE5E8CE),
        body: SafeArea(
          bottom: false,
          child: _isLoading
              ? Center(
                  child: CircularProgressIndicator(
                    color: isDark
                        ? const Color(0xFF2EB872)
                        : const Color(0xFF1F8A50),
                  ),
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
  final String? trailing;

  const _SectionLabel(this.text, {this.optional = false, this.trailing});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final metaColor =
        isDark ? const Color(0xFF767886) : const Color(0xFF7E808A);
    return Row(
      children: [
        Flexible(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: isDark
                  ? const Color(0xFFF2F3F7)
                  : const Color(0xFF181A20),
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        if (optional) ...[
          const SizedBox(width: 6),
          Text(
            '(Optional)',
            style: TextStyle(
              color: metaColor,
              fontSize: 12.5,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
        if (trailing != null) ...[
          const Spacer(),
          Text(
            trailing!,
            style: TextStyle(
              color: isDark
                  ? const Color(0xFF8E909E)
                  : const Color(0xFF7E808A),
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
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final selectedBg =
        isDark ? const Color(0xFF173325) : const Color(0xFFE6F0EA);
    final selectedFg =
        isDark ? const Color(0xFF4ADE80) : const Color(0xFF1F6E43);
    final selectedCheck =
        isDark ? const Color(0xFF4ADE80) : const Color(0xFF1F6E43);
    final unselectedBg =
        isDark ? const Color(0xFF1E2029) : const Color(0xFFFFFFFF);
    final unselectedBorder =
        isDark ? const Color(0xFF2B2E3B) : const Color(0xFFE4E2D8);
    final unselectedFg =
        isDark ? const Color(0xFFB0B2BF) : const Color(0xFF444750);

    return _SpringyTap(
      pressedScale: pressedScale,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 10),
        decoration: BoxDecoration(
          color: selected ? selectedBg : unselectedBg,
          borderRadius: BorderRadius.circular(999),
          border: selected
              ? Border.all(
                  color: isDark
                      ? const Color(0xFF4ADE80)
                      : const Color(0xFF1F6E43),
                  width: 1.2,
                )
              : Border.all(
                  color: unselectedBorder,
                  width: 1.0,
                ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (selected) ...[
              Icon(
                Icons.check_rounded,
                size: 14,
                color: selectedCheck,
              ),
              const SizedBox(width: 5),
            ],
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: selected ? selectedFg : unselectedFg,
                  fontSize: 13.5,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ),
          ],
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
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final fgColor =
        isDark ? const Color(0xFFD8DAE3) : const Color(0xFF32353D);
    return _SpringyTap(
      pressedScale: 0.93,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 10),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF1E2029) : const Color(0xFFFFFFFF),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: isDark ? const Color(0xFF3C3F4E) : const Color(0xFFCBC8BC),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.add_rounded, size: 16, color: fgColor),
            const SizedBox(width: 4),
            Text(
              'Add custom',
              style: TextStyle(
                color: fgColor,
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
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final errorColor =
        isDark ? const Color(0xFFFF7585) : const Color(0xFFB84A4A);
    final inputBorder =
        isDark ? const Color(0xFF2D2F3A) : const Color(0xFFE2E0D6);
    final focusBorder =
        isDark ? const Color(0xFF2EB872) : const Color(0xFF181A20);

    return AlertDialog(
      backgroundColor:
          isDark ? const Color(0xFF1C1D22) : const Color(0xFFFFFFFF),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(
          color: isDark ? const Color(0xFF2E303C) : const Color(0xFFE2E0D6),
          width: 1.0,
        ),
      ),
      title: Text(
        widget.title,
        style: TextStyle(
          color: isDark ? const Color(0xFFFFFFFF) : const Color(0xFF181A20),
          fontSize: 18,
          fontWeight: FontWeight.w800,
        ),
      ),
      content: TextField(
        controller: _controller,
        autofocus: true,
        textCapitalization: TextCapitalization.words,
        style: TextStyle(
          color: isDark ? const Color(0xFFFFFFFF) : const Color(0xFF181A20),
          fontSize: 14.5,
        ),
        onChanged: (value) {
          if (_errorText != null && value.trim().isNotEmpty) {
            setState(() => _errorText = null);
          }
        },
        decoration: InputDecoration(
          hintText: widget.hint,
          hintStyle: TextStyle(
            color: isDark ? const Color(0xFF6C6E7C) : const Color(0xFF8A8C96),
            fontSize: 13.5,
          ),
          errorText: _errorText,
          errorStyle: TextStyle(color: errorColor, fontSize: 12),
          filled: true,
          fillColor:
              isDark ? const Color(0xFF16171C) : const Color(0xFFFAF9F4),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: inputBorder),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: inputBorder),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: focusBorder, width: 1.4),
          ),
          errorBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: errorColor),
          ),
          focusedErrorBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: errorColor, width: 1.5),
          ),
        ),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(
            'Cancel',
            style: TextStyle(
              color:
                  isDark ? const Color(0xFF9A9AA6) : const Color(0xFF6C6E78),
            ),
          ),
        ),
        ElevatedButton(
          onPressed: _submit,
          style: ElevatedButton.styleFrom(
            backgroundColor:
                isDark ? const Color(0xFFF4F5F7) : const Color(0xFF181A20),
            foregroundColor:
                isDark ? const Color(0xFF121215) : const Color(0xFFFFFFFF),
            disabledBackgroundColor:
                isDark ? const Color(0xFF252730) : const Color(0xFFE6E4DC),
            disabledForegroundColor:
                isDark ? const Color(0xFF6A6C7A) : const Color(0xFF9A9CA6),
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
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bool isDisabled = widget.isLoading;
    final Color disabledBg =
        isDark ? const Color(0xFF22242C) : const Color(0xFFE6E4DC);
    final Color disabledFg =
        isDark ? const Color(0xFF686B78) : const Color(0xFF9A9CA6);
    final Color darkEnabledBg =
        _pressed ? const Color(0xFF196E41) : const Color(0xFF1E844E);
    final Color lightEnabledBg =
        _pressed ? const Color(0xFF24342B) : const Color(0xFF18241D);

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
          height: 54,
          decoration: BoxDecoration(
            color: isDisabled
                ? disabledBg
                : (isDark ? darkEnabledBg : lightEnabledBg),
            borderRadius: BorderRadius.circular(16),
            boxShadow: isDisabled
                ? const []
                : [
                    BoxShadow(
                      color: isDark
                          ? Colors.black.withValues(alpha: 0.34)
                          : const Color(0xFF18241D).withValues(alpha: 0.18),
                      blurRadius: 16,
                      offset: const Offset(0, 6),
                    ),
                  ],
          ),
          alignment: Alignment.center,
          child: widget.isLoading
              ? SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                    color: disabledFg,
                    strokeWidth: 2.4,
                  ),
                )
              : Text(
                  widget.label,
                  style: TextStyle(
                    color: isDisabled ? disabledFg : const Color(0xFFFFFFFF),
                    fontSize: 15.5,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.1,
                  ),
                ),
        ),
      ),
    );
  }
}
