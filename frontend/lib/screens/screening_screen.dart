import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PathMetric;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:frontend/core/api_constants.dart';
import 'package:frontend/core/app_routes.dart';
import 'package:frontend/core/home_palette.dart';
import 'package:frontend/core/user_storage.dart';
import 'package:frontend/services/history_service.dart';
import 'package:frontend/services/sync_service.dart';
import 'package:frontend/widgets/app_walkthrough_overlay.dart';
import 'package:frontend/widgets/care_sense_toast.dart';
import 'package:frontend/widgets/squishy_card.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'history_screen.dart';
import 'result_screen.dart';

/// Computes age in whole years from an ISO `YYYY-MM-DD` date of birth string,
/// clamped to the screening stepper's `1..120` range.
int? computeAgeFromDob(String? dobIso, {DateTime? now}) {
  if (dobIso == null || dobIso.trim().isEmpty) return null;
  final parsed = DateTime.tryParse(dobIso.trim());
  if (parsed == null) return null;
  final today = now ?? DateTime.now();
  int age = today.year - parsed.year;
  if (today.month < parsed.month ||
      (today.month == parsed.month && today.day < parsed.day)) {
    age--;
  }
  if (age < 0) return null;
  return age.clamp(1, 120);
}

/// Maps Health Profile `biological_sex` values to the screening gender options.
String? mapBiologicalSexToScreeningGender(String? biologicalSex) {
  if (biologicalSex == null) return null;
  switch (biologicalSex.trim().toLowerCase()) {
    case 'male':
      return 'Male';
    case 'female':
      return 'Female';
    case 'other':
    case 'others':
      return 'Other';
    default:
      return null;
  }
}

const String kScreeningDisabledUserMessage =
    'Skin Spot Check is only available in local demo mode (disabled on cloud preview).';

/// Maps screening API error status/body into a friendly user-facing message.
String formatScreeningErrorMessage(int statusCode, String responseBody) {
  try {
    final decoded = jsonDecode(responseBody);
    if (decoded is Map && decoded['code']?.toString() == 'SCREENING_DISABLED') {
      return kScreeningDisabledUserMessage;
    }
  } catch (_) {}
  if (statusCode == 503) {
    return kScreeningDisabledUserMessage;
  }
  return 'Server Error: $statusCode';
}

class ScreeningScreen extends StatefulWidget {
  final http.Client? httpClient;

  const ScreeningScreen({super.key, this.httpClient});

  @override
  State<ScreeningScreen> createState() => _ScreeningScreenState();
}

class _ScreeningScreenState extends State<ScreeningScreen>
    with SingleTickerProviderStateMixin {
  static const int _minAge = 1;
  static const int _maxAge = 120;
  static const int _defaultNeutralAge = 30;
  static const String _defaultNeutralGender = 'Other';
  static const List<String> _genders = ['Male', 'Female', 'Other'];
  static const List<String> _localizations = [
    'abdomen',
    'back',
    'chest',
    'ear',
    'face',
    'foot',
    'genital',
    'hand',
    'lower extremity',
    'neck',
    'scalp',
    'trunk',
    'upper extremity',
    'unknown',
  ];

  final HomePalette _p = HomePalette.active;
  final ImagePicker _picker = ImagePicker();
  late final AnimationController _entranceController;

  Timer? _ageRepeatDelayTimer;
  Timer? _ageRepeatTimer;
  bool _didStartEntrance = false;

  File? _image;
  bool _isLoading = false;
  String _localization = 'abdomen';
  int _age = _defaultNeutralAge;
  String _gender = _defaultNeutralGender;

  // Health profile tracking for dynamic `From profile` / `Adjusted` label.
  int? _profileAge;
  String? _profileGender;
  bool _userEditedAge = false;
  bool _userEditedGender = false;

  // Local micro-interaction states.
  int _agePulseTick = 0;
  int _ctaPopTick = 0;

  // Contextual first-visit walkthrough keys & controller.
  final GlobalKey _wkPhotoKey = GlobalKey();
  final GlobalKey _wkDetailsKey = GlobalKey();
  final GlobalKey _wkHistoryKey = GlobalKey();
  late final AppWalkthroughController _walkthroughController;

  bool get _reduceMotion =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  bool get _hasProfilePrefill => _profileAge != null || _profileGender != null;

  bool get _matchesProfile {
    if (!_hasProfilePrefill) return false;
    final ageMatches = _profileAge == null || _age == _profileAge;
    final genderMatches = _profileGender == null || _gender == _profileGender;
    return ageMatches && genderMatches;
  }

  @override
  void initState() {
    super.initState();
    _entranceController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 520),
    );
    SyncService.syncCompletedTick.addListener(_onProfileSyncUpdated);
    UserStorage.accountChangedTick.addListener(_onAccountChanged);
    _walkthroughController = AppWalkthroughController(
      contextProvider: () => context,
    );
    _prefillFromHealthProfile();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _maybeStartPageWalkthrough();
    });
  }

  Future<void> _maybeStartPageWalkthrough() async {
    final userId = await WalkthroughService.currentUserId();
    final shouldShow = await WalkthroughService.shouldShowForTab(
      'screening',
      userId: userId,
    );
    if (!shouldShow || !mounted) return;
    await Future<void>.delayed(const Duration(milliseconds: 220));
    if (!mounted) return;
    await _walkthroughController.startTabTour(
      userId: userId,
      tabKey: 'screening',
      tabLabel: 'Spot Check',
      steps: [
        WalkthroughStep(
          targetKey: _wkPhotoKey,
          title: 'Capture Spot Photo',
          description: 'Take or upload a clear, well-lit photo of the spot.',
          borderRadius: 18,
        ),
        WalkthroughStep(
          targetKey: _wkDetailsKey,
          title: 'Spot Details',
          description:
              'Age & Gender auto-fill from your profile — just pick the body location.',
          borderRadius: 18,
        ),
        WalkthroughStep(
          targetKey: _wkHistoryKey,
          title: 'Screening History',
          description: 'Review past screenings anytime.',
          borderRadius: 99,
        ),
      ],
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_didStartEntrance) {
      _didStartEntrance = true;
      if (_reduceMotion) {
        _entranceController.value = 1.0;
      } else {
        _entranceController.forward();
      }
    }
  }

  @override
  void dispose() {
    _stopAgeRepeat();
    _walkthroughController.dispose();
    SyncService.syncCompletedTick.removeListener(_onProfileSyncUpdated);
    UserStorage.accountChangedTick.removeListener(_onAccountChanged);
    _entranceController.dispose();
    super.dispose();
  }

  void _onProfileSyncUpdated() {
    if (!mounted) return;
    _prefillFromHealthProfile();
  }

  void _onAccountChanged() {
    if (!mounted) return;
    setState(() {
      _profileAge = null;
      _profileGender = null;
      _userEditedAge = false;
      _userEditedGender = false;
      _age = _defaultNeutralAge;
      _gender = _defaultNeutralGender;
    });
    _prefillFromHealthProfile();
  }

  void _startAgeRepeat(int delta) {
    _stopAgeRepeat();
    _ageRepeatDelayTimer = Timer(const Duration(milliseconds: 380), () {
      _ageRepeatTimer = Timer.periodic(const Duration(milliseconds: 90), (_) {
        if (!mounted) {
          _stopAgeRepeat();
          return;
        }
        final next = _age + delta;
        if (next < _minAge || next > _maxAge) {
          _stopAgeRepeat();
          return;
        }
        HapticFeedback.selectionClick();
        _setAge(next, pulse: true);
      });
    });
  }

  void _stopAgeRepeat() {
    _ageRepeatDelayTimer?.cancel();
    _ageRepeatDelayTimer = null;
    _ageRepeatTimer?.cancel();
    _ageRepeatTimer = null;
  }

  void _setAge(int value, {bool markUserEdited = true, bool pulse = false}) {
    final clamped = value.clamp(_minAge, _maxAge);
    setState(() {
      if (markUserEdited) _userEditedAge = true;
      if (pulse && clamped != _age) _agePulseTick++;
      _age = clamped;
    });
  }

  Future<void> _showAgeInputDialog() async {
    final result = await showDialog<int>(
      context: context,
      builder: (_) => _AgeInputDialog(initialAge: _age),
    );
    if (result != null && mounted) {
      _setAge(result, pulse: true);
    }
  }

  Future<void> _prefillFromHealthProfile() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      try {
        await prefs.reload();
      } catch (_) {}
      final profile = await SyncService.loadLocalProfile();
      if (!mounted) return;

      final ageFromProfile =
          computeAgeFromDob(profile['date_of_birth']?.toString());
      final genderFromProfile = mapBiologicalSexToScreeningGender(
        profile['biological_sex']?.toString(),
      );

      final applyAge = ageFromProfile != null && !_userEditedAge;
      final applyGender = genderFromProfile != null && !_userEditedGender;

      setState(() {
        _profileAge = ageFromProfile;
        _profileGender = genderFromProfile;
        if (applyAge) _age = ageFromProfile;
        if (applyGender) _gender = genderFromProfile;
      });
    } catch (e) {
      debugPrint('[Screening] Could not prefill Health Profile: $e');
    }
  }

  Future<void> _pickImage(ImageSource source) async {
    final picked = await _picker.pickImage(source: source);
    if (picked != null && mounted) {
      final wasEmpty = _image == null;
      setState(() {
        _image = File(picked.path);
        if (wasEmpty) _ctaPopTick++;
      });
      if (wasEmpty) {
        HapticFeedback.lightImpact();
      }
    }
  }

  void _showImageSourceSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        final isDark = Theme.of(sheetContext).brightness == Brightness.dark;
        return Container(
          decoration: BoxDecoration(
            color: isDark ? const Color(0xFF18191F) : _p.surface,
            borderRadius:
                const BorderRadius.vertical(top: Radius.circular(28)),
            border: isDark
                ? const Border(
                    top: BorderSide(color: Color(0xFF2B2E3B), width: 1),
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
                        color: isDark ? const Color(0xFF3A3D4C) : _p.border,
                        borderRadius: BorderRadius.circular(99),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Upload spot photo',
                    style: TextStyle(
                      color: isDark ? Colors.white : _p.inkPrimary,
                      fontSize: 19,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.3,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Use a clear, well-lit close-up photo so the spot is easy to inspect.',
                    style: TextStyle(
                      color: isDark
                          ? const Color(0xFF9A9CA8)
                          : _p.inkSecondary,
                      fontSize: 13,
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: 18),
                  Row(
                    children: [
                      Expanded(
                        child: SquishyCard(
                          pressedScale: 0.97,
                          selectionHaptic: true,
                          onTap: () {
                            Navigator.pop(sheetContext);
                            _pickImage(ImageSource.camera);
                          },
                          child: Container(
                            padding: const EdgeInsets.all(18),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? const Color(0xFF262834)
                                  : _p.inkPrimary,
                              borderRadius: BorderRadius.circular(20),
                              border: isDark
                                  ? Border.all(
                                      color: const Color(0xFF3A3E50),
                                    )
                                  : null,
                              boxShadow: isDark
                                  ? null
                                  : [
                                      BoxShadow(
                                        color: _p.inkPrimary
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
                                        : _p.surface.withValues(alpha: 0.12),
                                    shape: BoxShape.circle,
                                  ),
                                  child: Icon(
                                    Icons.camera_alt_outlined,
                                    color: isDark ? Colors.white : _p.surface,
                                    size: 22,
                                  ),
                                ),
                                const SizedBox(height: 16),
                                Text(
                                  'Take photo',
                                  style: TextStyle(
                                    color: isDark ? Colors.white : _p.surface,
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
                                        : _p.border,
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
                        child: SquishyCard(
                          pressedScale: 0.97,
                          selectionHaptic: true,
                          onTap: () {
                            Navigator.pop(sheetContext);
                            _pickImage(ImageSource.gallery);
                          },
                          child: Container(
                            padding: const EdgeInsets.all(18),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? const Color(0xFF131419)
                                  : _p.accentSoft,
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(
                                color: isDark
                                    ? const Color(0xFF262833)
                                    : _p.border,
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
                                        : _p.surface,
                                    shape: BoxShape.circle,
                                    border: isDark
                                        ? null
                                        : Border.all(color: _p.border),
                                  ),
                                  child: Icon(
                                    Icons.photo_library_outlined,
                                    color: isDark
                                        ? const Color(0xFFD8DAE3)
                                        : _p.accentDeep,
                                    size: 22,
                                  ),
                                ),
                                const SizedBox(height: 16),
                                Text(
                                  'Gallery',
                                  style: TextStyle(
                                    color: isDark
                                        ? const Color(0xFFECEEF4)
                                        : _p.inkPrimary,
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
                                        : _p.inkSecondary,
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

  Future<void> _analyzeImage() async {
    if (_image == null) return;

    setState(() => _isLoading = true);

    try {
      final uri = Uri.parse(ApiConstants.predictEndpoint);

      final request = http.MultipartRequest('POST', uri)
        ..headers['X-Pinggy-No-Screen'] = 'true'
        ..headers['User-Agent'] = 'CareSenseApp/1.0'
        ..fields['localization'] = _localization
        ..fields['age'] = _age.toString()
        ..fields['sex'] = _gender.toLowerCase()
        ..files.add(await http.MultipartFile.fromPath('file', _image!.path));

      final response = widget.httpClient != null
          ? await widget.httpClient!.send(request).timeout(ApiConstants.mlTimeout)
          : await request.send().timeout(ApiConstants.mlTimeout);
      final respStr =
          await response.stream.bytesToString().timeout(ApiConstants.mlTimeout);

      if (response.statusCode == 200) {
        final data = jsonDecode(respStr);
        final rawWarning = data['quality_warning'];
        final String? qualityWarning =
            (rawWarning is String && rawWarning.trim().isNotEmpty)
                ? rawWarning.trim()
                : null;
        final bool hairRemovalApplied = data['hair_removal_applied'] == true;
        final String? occlusionZone = data['occlusion_zone']?.toString();
        final double? hairRatio = data['hair_ratio'] is num
            ? (data['hair_ratio'] as num).toDouble()
            : null;

        await HistoryService.saveResult({
          'date': DateTime.now().toIso8601String(),
          'localization': _localization,
          'prediction': data['prediction'],
          'confidence': data['confidence'],
          'riskTier': data['risk_tier'],
          'age': _age,
          'gender': _gender,
          'message': data['message'],
          'heatmapBase64': data['heatmap_base64'],
          'imagePath': _image!.path,
          'hairRatio': ?hairRatio,
          'occlusionZone': ?occlusionZone,
          'hairRemovalApplied': hairRemovalApplied,
          'qualityWarning': ?qualityWarning,
        });

        if (!mounted) return;
        Navigator.pushReplacement(
          context,
          CareSensePageRoute(
            builder: (context) => ResultScreen(
              prediction: data['prediction'],
              confidence: (data['confidence'] as num).toDouble(),
              riskTier: data['risk_tier'],
              message: data['message'],
              heatmapBase64: data['heatmap_base64'],
              originalImagePath: _image!.path,
              age: _age,
              gender: _gender,
              localization: _localization,
              hairRatio: hairRatio,
              occlusionZone: occlusionZone,
              hairRemovalApplied: hairRemovalApplied,
              qualityWarning: qualityWarning,
            ),
          ),
        );
      } else {
        if (mounted) {
          showCareSenseToast(
            context,
            formatScreeningErrorMessage(response.statusCode, respStr),
            isError: true,
            bottomOffset: 108,
          );
        }
      }
    } catch (e) {
      debugPrint('Screening network error: $e');
      if (mounted) {
        final sanitized = sanitizeToastMessage(e.toString());
        final msg = sanitized == e.toString()
            ? 'Could not analyze spot photo. Please try again.'
            : sanitized;
        CareSenseToast.show(
          context,
          msg,
          isError: true,
          bottomOffset: 108,
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  String _formatLocationLabel(String loc) {
    if (loc.isEmpty) return loc;
    return loc.substring(0, 1).toUpperCase() + loc.substring(1);
  }

  Widget _buildStaggeredBlock({
    required int index,
    required Widget child,
    double slideY = 0.08,
  }) {
    final start = (index * 0.115).clamp(0.0, 0.55);
    final end = (start + 0.52).clamp(0.0, 1.0);
    final curved = CurvedAnimation(
      parent: _entranceController,
      curve: Interval(start, end, curve: Curves.easeOutCubic),
    );
    return FadeTransition(
      opacity: curved,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: Offset(0, slideY),
          end: Offset.zero,
        ).animate(curved),
        child: child,
      ),
    );
  }

  Widget _buildHeader(BuildContext context, bool isDark) {
    final topPadding = MediaQuery.paddingOf(context).top;
    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(10, topPadding + 8, 16, 14),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF18191F) : _p.surface,
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(24)),
        border: Border(
          bottom: BorderSide(
            color: isDark ? const Color(0xFF262832) : _p.border,
            width: 1,
          ),
        ),
        boxShadow: isDark
            ? null
            : [
                BoxShadow(
                  color: _p.inkPrimary.withValues(alpha: 0.045),
                  blurRadius: 14,
                  offset: const Offset(0, 4),
                ),
              ],
      ),
      child: Row(
        children: [
          IconButton(
            onPressed: () {
              HapticFeedback.selectionClick();
              Navigator.maybePop(context);
            },
            icon: Icon(
              Icons.arrow_back_rounded,
              color: isDark ? Colors.white : _p.inkPrimary,
            ),
            tooltip: 'Back',
          ),
          const SizedBox(width: 2),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Skin Spot Check',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: isDark ? Colors.white : _p.inkPrimary,
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.3,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  'Visual lesion screening',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: isDark
                        ? const Color(0xFF9A9CA8)
                        : _p.inkSecondary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          SquishyCard(
            pressedScale: 0.94,
            selectionHaptic: true,
            onTap: () {
              Navigator.push(
                context,
                CareSensePageRoute(builder: (context) => const HistoryScreen()),
              );
            },
            child: Tooltip(
              message: 'Recent Screenings',
              child: Container(
                key: _wkHistoryKey,
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: isDark ? const Color(0xFF22242E) : Colors.white,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: isDark ? const Color(0xFF323544) : _p.border,
                  ),
                ),
                child: Icon(
                  Icons.history_rounded,
                  size: 20,
                  color: isDark ? const Color(0xFFE6E8F0) : _p.inkPrimary,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildResearchNotice(bool isDark) {
    final mutedColor =
        isDark ? const Color(0xFF8C8F9E) : const Color(0xFF6A6D76);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1.5),
            child: Icon(
              Icons.science_outlined,
              size: 14,
              color: mutedColor,
            ),
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              'Research preview · Trained on HAM10000 dermoscopic images (not validated for phone photos).',
              style: TextStyle(
                color: mutedColor,
                fontSize: 12,
                height: 1.35,
                fontWeight: FontWeight.w400,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showLocationPickerSheet() async {
    FocusScope.of(context).unfocus();
    final maxHeight = MediaQuery.sizeOf(context).height * 0.56;
    await showModalBottomSheet<void>(
        context: context,
        backgroundColor: Colors.transparent,
        isScrollControlled: true,
        builder: (sheetContext) {
          final isDark = Theme.of(sheetContext).brightness == Brightness.dark;
          final dividerColor =
              isDark ? const Color(0xFF272A36) : const Color(0xFFEAE8DF);
          return Container(
            decoration: BoxDecoration(
              color: isDark ? const Color(0xFF18191F) : Colors.white,
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(24)),
              border: isDark
                  ? const Border(
                      top: BorderSide(color: Color(0xFF2B2E3B), width: 1),
                    )
                  : null,
            ),
            child: SafeArea(
              top: false,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: maxHeight),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const SizedBox(height: 12),
                    Center(
                      child: Container(
                        width: 36,
                        height: 4,
                        decoration: BoxDecoration(
                          color: isDark
                              ? const Color(0xFF3A3D4C)
                              : const Color(0xFFDCDAD0),
                          borderRadius: BorderRadius.circular(99),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 14, 20, 12),
                      child: Text(
                        'Body Location',
                        style: TextStyle(
                          color: isDark ? Colors.white : const Color(0xFF14161B),
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.2,
                        ),
                      ),
                    ),
                    Divider(height: 1, thickness: 1, color: dividerColor),
                    Flexible(
                      child: ListView.separated(
                        shrinkWrap: true,
                        padding: const EdgeInsets.only(bottom: 12),
                        itemCount: _localizations.length,
                        separatorBuilder: (_, _) => Divider(
                          height: 1,
                          thickness: 1,
                          indent: 20,
                          endIndent: 20,
                          color: dividerColor,
                        ),
                        itemBuilder: (_, index) {
                          final loc = _localizations[index];
                          final selected = loc == _localization;
                          return Material(
                            color: Colors.transparent,
                            child: InkWell(
                              onTap: () {
                                HapticFeedback.selectionClick();
                                setState(() => _localization = loc);
                                Navigator.pop(sheetContext);
                              },
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 20,
                                  vertical: 14,
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        _formatLocationLabel(loc),
                                        style: TextStyle(
                                          color: isDark
                                              ? (selected
                                                  ? const Color(0xFF4ADE80)
                                                  : const Color(0xFFE4E6EE))
                                              : (selected
                                                  ? const Color(0xFF1F6E43)
                                                  : const Color(0xFF1B201C)),
                                          fontSize: 15,
                                          fontWeight: selected
                                              ? FontWeight.w600
                                              : FontWeight.w400,
                                        ),
                                      ),
                                    ),
                                    if (selected)
                                      Icon(
                                        Icons.check_rounded,
                                        size: 20,
                                        color: isDark
                                            ? const Color(0xFF4ADE80)
                                            : const Color(0xFF1F6E43),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      );
  }

  void _openFullScreenPhoto() {
    if (_image == null) return;
    HapticFeedback.selectionClick();
    showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.94),
      builder: (dialogContext) => _FullScreenSpotPhotoViewer(file: _image!),
    );
  }

  Widget _buildPhotoCard(bool isDark) {
    final sizeDuration =
        _reduceMotion ? Duration.zero : const Duration(milliseconds: 260);
    final switchDuration =
        _reduceMotion ? Duration.zero : const Duration(milliseconds: 240);

    return AnimatedSize(
      duration: sizeDuration,
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: AnimatedSwitcher(
        duration: switchDuration,
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        transitionBuilder: (child, animation) {
          return FadeTransition(
            opacity: animation,
            child: ScaleTransition(
              scale: Tween<double>(begin: 0.96, end: 1.0).animate(animation),
              child: child,
            ),
          );
        },
        child: _image == null
            ? KeyedSubtree(
                key: const ValueKey('photo-empty'),
                child: _buildEmptyPhotoState(isDark),
              )
            : KeyedSubtree(
                key: ValueKey('photo-selected-${_image!.path}'),
                child: _buildSelectedPhotoState(isDark),
              ),
      ),
    );
  }

  Widget _buildEmptyPhotoState(bool isDark) {
    void openPicker() {
      HapticFeedback.lightImpact();
      _showImageSourceSheet();
    }

    final Widget iconCircle = Container(
      width: 56,
      height: 56,
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF252834) : const Color(0xFFEDF3EE),
        shape: BoxShape.circle,
      ),
      child: Icon(
        Icons.add_a_photo_outlined,
        size: 26,
        color: isDark ? const Color(0xFF34C77B) : const Color(0xFF1F6E43),
      ),
    );

    return SquishyCard(
      pressedScale: 0.98,
      lightHaptic: true,
      onTap: openPicker,
      child: CustomPaint(
        painter: _DashedRoundedBorderPainter(
          color: isDark ? const Color(0xFF343848) : const Color(0xFFCFCDBB),
          borderRadius: 18,
          strokeWidth: 1.35,
          dashWidth: 7,
          dashGap: 5,
        ),
        child: Container(
          width: double.infinity,
          height: 185,
          padding: const EdgeInsets.symmetric(horizontal: 20),
          decoration: BoxDecoration(
            color: isDark ? const Color(0xFF1E2029) : Colors.white,
            borderRadius: BorderRadius.circular(18),
            boxShadow: isDark
                ? null
                : const [
                    BoxShadow(
                      color: Color(0x0A18241D),
                      blurRadius: 10,
                      offset: Offset(0, 3),
                    ),
                  ],
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _reduceMotion
                  ? iconCircle
                  : TweenAnimationBuilder<double>(
                      tween: Tween<double>(begin: 0.88, end: 1.0),
                      duration: const Duration(milliseconds: 420),
                      curve: Curves.easeOutBack,
                      builder: (_, value, child) {
                        return Opacity(
                          opacity: value.clamp(0.0, 1.0),
                          child: Transform.scale(scale: value, child: child),
                        );
                      },
                      child: iconCircle,
                    ),
              const SizedBox(height: 14),
              Text(
                'Upload spot photo',
                style: TextStyle(
                  color: isDark ? Colors.white : const Color(0xFF14161B),
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -0.15,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Tap to take a photo or choose from gallery',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: isDark
                      ? const Color(0xFF9A9CA8)
                      : const Color(0xFF6A6D76),
                  fontSize: 13,
                  fontWeight: FontWeight.w400,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSelectedPhotoState(bool isDark) {
    return Container(
      width: double.infinity,
      height: 185,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isDark ? const Color(0xFF2B2E3B) : const Color(0xFFE4E2D8),
          width: 1.0,
        ),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(17),
        child: Stack(
          fit: StackFit.expand,
          children: [
            // Full-photo tap opens zoomable viewer (mirrors Scan Prescription)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _openFullScreenPhoto,
              child: Image.file(
                _image!,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => Container(
                  color: isDark ? const Color(0xFF1E2029) : Colors.white,
                  alignment: Alignment.center,
                  child: Icon(
                    Icons.broken_image_outlined,
                    size: 40,
                    color: isDark ? const Color(0xFF7E8190) : _p.inkMuted,
                  ),
                ),
              ),
            ),
            // Subtle bottom scrim for overlay legibility
            const Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: 80,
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
            // Top-right remove button
            Positioned(
              top: 10,
              right: 10,
              child: SquishyCard(
                pressedScale: 0.92,
                selectionHaptic: true,
                onTap: () => setState(() => _image = null),
                child: Tooltip(
                  message: 'Remove photo',
                  child: Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      color: const Color(0xB3121215),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.16),
                      ),
                    ),
                    child: const Icon(
                      Icons.close_rounded,
                      size: 16,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
            ),
            // Bottom-left Zoom control
            Positioned(
              left: 12,
              bottom: 12,
              child: GestureDetector(
                onTap: _openFullScreenPhoto,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0x9916171C),
                    borderRadius: BorderRadius.circular(99),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.14),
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
                        'Zoom',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            // Bottom-right Change control
            Positioned(
              right: 12,
              bottom: 12,
              child: SquishyCard(
                pressedScale: 0.95,
                selectionHaptic: true,
                onTap: _showImageSourceSheet,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xB3121215),
                    borderRadius: BorderRadius.circular(99),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.18),
                    ),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.photo_camera_outlined,
                        size: 14,
                        color: Colors.white,
                      ),
                      SizedBox(width: 5),
                      Text(
                        'Change',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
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

  Widget _buildProfileBadge(bool isDark) {
    Widget badge;
    if (!_hasProfilePrefill) {
      badge = const SizedBox.shrink(key: ValueKey('badge-none'));
    } else if (_matchesProfile) {
      badge = Text(
        'From profile',
        key: const ValueKey('badge-profile'),
        style: TextStyle(
          color: isDark ? const Color(0xFF4ADE80) : const Color(0xFF1F6E43),
          fontSize: 12,
          fontWeight: FontWeight.w500,
        ),
      );
    } else {
      badge = Text(
        'Adjusted',
        key: const ValueKey('badge-adjusted'),
        style: TextStyle(
          color: isDark ? const Color(0xFF8C8F9E) : const Color(0xFF6A6D76),
          fontSize: 12,
          fontWeight: FontWeight.w500,
        ),
      );
    }

    return AnimatedSwitcher(
      duration:
          _reduceMotion ? Duration.zero : const Duration(milliseconds: 180),
      child: badge,
    );
  }

  Widget _buildStepperCircleButton({
    required IconData icon,
    required String tooltip,
    required bool enabled,
    required bool isDark,
    required int delta,
    required VoidCallback onTap,
  }) {
    final bgColor = isDark ? const Color(0xFF282B36) : const Color(0xFFF2F1EA);
    final fgColor = enabled
        ? (isDark ? const Color(0xFFE8EAEF) : const Color(0xFF1B201C))
        : (isDark ? const Color(0xFF4A4D5C) : const Color(0xFFB5B3A8));

    return Listener(
      onPointerDown: (_) {
        if (enabled) _startAgeRepeat(delta);
      },
      onPointerUp: (_) => _stopAgeRepeat(),
      onPointerCancel: (_) => _stopAgeRepeat(),
      child: Tooltip(
        message: tooltip,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: enabled
                ? () {
                    HapticFeedback.selectionClick();
                    onTap();
                  }
                : null,
            customBorder: const CircleBorder(),
            child: Ink(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: bgColor,
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 17, color: fgColor),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSpotDetailsCard(bool isDark) {
    final canDecrement = _age > _minAge;
    final canIncrement = _age < _maxAge;
    final animDuration =
        _reduceMotion ? Duration.zero : const Duration(milliseconds: 180);
    final dividerColor =
        isDark ? const Color(0xFF272A36) : const Color(0xFFEAE8DF);
    final labelColor =
        isDark ? const Color(0xFFE8EAEF) : const Color(0xFF1B201C);

    return Container(
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1E2029) : Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isDark ? const Color(0xFF2B2E3B) : const Color(0xFFE4E2D8),
          width: 1.0,
        ),
        boxShadow: isDark
            ? null
            : const [
                BoxShadow(
                  color: Color(0x0D18241D),
                  blurRadius: 10,
                  offset: Offset(0, 3),
                ),
              ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Section header row with vertical emerald accent bar
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
            child: Row(
              children: [
                Container(
                  width: 3,
                  height: 15,
                  decoration: BoxDecoration(
                    color: isDark
                        ? const Color(0xFF2EB872)
                        : const Color(0xFF1F6E43),
                    borderRadius: BorderRadius.circular(99),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Spot Details',
                    style: TextStyle(
                      color: isDark ? Colors.white : const Color(0xFF14161B),
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.15,
                    ),
                  ),
                ),
                _buildProfileBadge(isDark),
              ],
            ),
          ),

          // Row 1 — Age (inline borderless stepper)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 38),
              child: Row(
                children: [
                  Text(
                    'Age',
                    style: TextStyle(
                      color: labelColor,
                      fontSize: 14.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const Spacer(),
                  _buildStepperCircleButton(
                    icon: Icons.remove_rounded,
                    tooltip: 'Decrease age',
                    enabled: canDecrement,
                    isDark: isDark,
                    delta: -1,
                    onTap: () => _setAge(_age - 1, pulse: true),
                  ),
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _showAgeInputDialog,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minWidth: 68),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        child: TweenAnimationBuilder<double>(
                          key: ValueKey('age-pulse-$_agePulseTick'),
                          tween: Tween<double>(
                            begin: _agePulseTick > 0 && !_reduceMotion
                                ? 1.12
                                : 1.0,
                            end: 1.0,
                          ),
                          duration: const Duration(milliseconds: 160),
                          curve: Curves.easeOutBack,
                          builder: (_, scale, child) => Transform.scale(
                            scale: scale,
                            child: child,
                          ),
                          child: Text(
                            '$_age yrs',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: isDark
                                  ? Colors.white
                                  : const Color(0xFF14161B),
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  _buildStepperCircleButton(
                    icon: Icons.add_rounded,
                    tooltip: 'Increase age',
                    enabled: canIncrement,
                    isDark: isDark,
                    delta: 1,
                    onTap: () => _setAge(_age + 1, pulse: true),
                  ),
                ],
              ),
            ),
          ),

          Divider(
            height: 1,
            thickness: 1,
            indent: 16,
            endIndent: 16,
            color: dividerColor,
          ),

          // Row 2 — Gender (compact borderless segmented switcher)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 38),
              child: Row(
                children: [
                  Text(
                    'Gender',
                    style: TextStyle(
                      color: labelColor,
                      fontSize: 14.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: Container(
                        padding: const EdgeInsets.all(3),
                        decoration: BoxDecoration(
                          color: isDark
                              ? const Color(0xFF14151B)
                              : const Color(0xFFF2F1EA),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: _genders.map((g) {
                            final selected = _gender == g;
                            return Flexible(
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () {
                                  HapticFeedback.selectionClick();
                                  setState(() {
                                    _userEditedGender = true;
                                    _gender = g;
                                  });
                                },
                                child: AnimatedContainer(
                                  duration: animDuration,
                                  curve: Curves.easeOutCubic,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 11,
                                    vertical: 7,
                                  ),
                                  decoration: BoxDecoration(
                                    color: selected
                                        ? (isDark
                                            ? const Color(0xFF1E844E)
                                            : const Color(0xFF18241D))
                                        : Colors.transparent,
                                    borderRadius: BorderRadius.circular(7),
                                  ),
                                  child: Text(
                                    g,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: selected
                                          ? Colors.white
                                          : (isDark
                                              ? const Color(0xFF9A9CA8)
                                              : const Color(0xFF5E616B)),
                                      fontSize: 12.5,
                                      fontWeight: selected
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                    ),
                                  ),
                                ),
                              ),
                            );
                          }).toList(),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),

          Divider(
            height: 1,
            thickness: 1,
            indent: 16,
            endIndent: 16,
            color: dividerColor,
          ),

          // Row 3 — Body Location (tappable settings row)
          Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: () {
                HapticFeedback.selectionClick();
                _showLocationPickerSheet();
              },
              borderRadius: const BorderRadius.vertical(
                bottom: Radius.circular(18),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 14, 15),
                child: Row(
                  children: [
                    Text(
                      'Body Location',
                      style: TextStyle(
                        color: labelColor,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          Flexible(
                            child: Text(
                              _formatLocationLabel(_localization),
                              key: ValueKey('loc-$_localization'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.right,
                              style: TextStyle(
                                color: isDark
                                    ? const Color(0xFFF2F3F7)
                                    : const Color(0xFF14161B),
                                fontSize: 14,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            Icons.chevron_right_rounded,
                            size: 19,
                            color: isDark
                                ? const Color(0xFF7E8190)
                                : const Color(0xFF8E919B),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStickyBottomBar(bool isDark) {
    final enabled = !_isLoading && _image != null;
    final activeVisual = _isLoading || enabled;
    final buttonFg = isDark
        ? (activeVisual ? Colors.white : const Color(0xFF646878))
        : (activeVisual ? _p.surface : _p.inkSecondary);

    final buttonBody = AnimatedContainer(
      duration:
          _reduceMotion ? Duration.zero : const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      height: 52,
      decoration: BoxDecoration(
        color: isDark
            ? (activeVisual ? null : const Color(0xFF232631))
            : (activeVisual ? _p.inkPrimary : _p.border),
        gradient: isDark && activeVisual
            ? const LinearGradient(
                colors: [Color(0xFF1E844E), Color(0xFF16693D)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              )
            : null,
        borderRadius: BorderRadius.circular(16),
        boxShadow: activeVisual && !isDark
            ? [
                BoxShadow(
                  color: _p.inkPrimary.withValues(alpha: 0.16),
                  blurRadius: 12,
                  offset: const Offset(0, 4),
                ),
              ]
            : const [],
      ),
      child: Center(
        child: AnimatedSwitcher(
          duration: _reduceMotion
              ? Duration.zero
              : const Duration(milliseconds: 200),
          child: _isLoading
              ? const Row(
                  key: ValueKey('cta-loading'),
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    ),
                    SizedBox(width: 10),
                    Text(
                      'Analyzing...',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 15.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                )
              : Text(
                  'Analyze Image',
                  key: const ValueKey('cta-idle'),
                  style: TextStyle(
                    color: buttonFg,
                    fontSize: 15.5,
                    fontWeight: isDark ? FontWeight.w600 : FontWeight.w700,
                  ),
                ),
        ),
      ),
    );

    return Container(
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF18191F) : _p.surface,
        border: Border(
          top: BorderSide(
            color: isDark ? const Color(0xFF262832) : _p.border,
            width: 1,
          ),
        ),
        boxShadow: isDark
            ? null
            : [
                BoxShadow(
                  color: _p.inkPrimary.withValues(alpha: 0.05),
                  blurRadius: 14,
                  offset: const Offset(0, -4),
                ),
              ],
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.info_outline_rounded,
                    size: 13,
                    color:
                        isDark ? const Color(0xFF8C8F9E) : _p.inkSecondary,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      'Informational only — not a medical diagnosis. Consult a doctor.',
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: isDark
                            ? const Color(0xFF8C8F9E)
                            : _p.inkSecondary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TweenAnimationBuilder<double>(
                key: ValueKey('cta-pop-$_ctaPopTick'),
                tween: Tween<double>(
                  begin: _ctaPopTick > 0 && !_reduceMotion ? 1.025 : 1.0,
                  end: 1.0,
                ),
                duration: const Duration(milliseconds: 260),
                curve: Curves.easeOutBack,
                builder: (_, scale, child) => Transform.scale(
                  scale: scale,
                  child: child,
                ),
                child: Semantics(
                  button: true,
                  enabled: enabled,
                  child: SquishyCard(
                    pressedScale: 0.97,
                    enableSquish: enabled,
                    lightHaptic: true,
                    onTap: enabled ? _analyzeImage : null,
                    child: buttonBody,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
        statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
      ),
      child: Scaffold(
        backgroundColor: isDark ? const Color(0xFF121215) : _p.canvas,
        body: Column(
          children: [
            _buildHeader(context, isDark),
            Expanded(
              child: SingleChildScrollView(
                physics: const ClampingScrollPhysics(
                  parent: AlwaysScrollableScrollPhysics(),
                ),
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildStaggeredBlock(
                      index: 0,
                      child: _buildResearchNotice(isDark),
                    ),
                    const SizedBox(height: 10),
                    _buildStaggeredBlock(
                      index: 1,
                      child: KeyedSubtree(
                        key: _wkPhotoKey,
                        child: _buildPhotoCard(isDark),
                      ),
                    ),
                    const SizedBox(height: 14),
                    _buildStaggeredBlock(
                      index: 2,
                      child: KeyedSubtree(
                        key: _wkDetailsKey,
                        child: _buildSpotDetailsCard(isDark),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            _buildStaggeredBlock(
              index: 3,
              slideY: 0.16,
              child: _buildStickyBottomBar(isDark),
            ),
          ],
        ),
      ),
    );
  }
}

class _AgeInputDialog extends StatefulWidget {
  final int initialAge;

  const _AgeInputDialog({required this.initialAge});

  @override
  State<_AgeInputDialog> createState() => _AgeInputDialogState();
}

class _AgeInputDialogState extends State<_AgeInputDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: '${widget.initialAge}');
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final parsed = int.tryParse(_controller.text.trim());
    Navigator.pop(context, parsed);
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return AlertDialog(
      backgroundColor: isDark ? const Color(0xFF1E2029) : Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: isDark
            ? const BorderSide(color: Color(0xFF2B2E3B))
            : BorderSide.none,
      ),
      titlePadding: const EdgeInsets.fromLTRB(22, 22, 22, 8),
      contentPadding: const EdgeInsets.fromLTRB(22, 0, 22, 18),
      actionsPadding: const EdgeInsets.fromLTRB(20, 0, 20, 18),
      title: Text(
        'Enter age',
        style: TextStyle(
          color: isDark ? Colors.white : const Color(0xFF14161B),
          fontSize: 18,
          fontWeight: FontWeight.w700,
        ),
      ),
      content: TextField(
        controller: _controller,
        autofocus: true,
        keyboardType: TextInputType.number,
        maxLength: 3,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        style: TextStyle(
          color: isDark ? Colors.white : const Color(0xFF14161B),
          fontSize: 16,
          fontWeight: FontWeight.w600,
        ),
        decoration: InputDecoration(
          counterText: '',
          suffixText: 'yrs',
          suffixStyle: TextStyle(
            color: isDark ? const Color(0xFF8C8F9E) : const Color(0xFF6A6D76),
          ),
          filled: true,
          fillColor: isDark ? const Color(0xFF131419) : const Color(0xFFF5F4EE),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 14,
            vertical: 12,
          ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(
              color: isDark ? const Color(0xFF2B2E3B) : const Color(0xFFE4E2D8),
            ),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(
              color: isDark ? const Color(0xFF2B2E3B) : const Color(0xFFE4E2D8),
            ),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(
              color: isDark ? const Color(0xFF2EB872) : const Color(0xFF1F6E43),
              width: 1.4,
            ),
          ),
        ),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        Row(
          children: [
            Expanded(
              child: TextButton(
                style: TextButton.styleFrom(
                  minimumSize: const Size.fromHeight(42),
                  backgroundColor: isDark
                      ? const Color(0xFF262936)
                      : const Color(0xFFF2F1EA),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                onPressed: () => Navigator.pop(context),
                child: Text(
                  'Cancel',
                  style: TextStyle(
                    color: isDark
                        ? const Color(0xFFD4D6E0)
                        : const Color(0xFF4A4D57),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: TextButton(
                style: TextButton.styleFrom(
                  minimumSize: const Size.fromHeight(42),
                  backgroundColor: isDark
                      ? const Color(0xFF1E844E)
                      : const Color(0xFF18241D),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                onPressed: _submit,
                child: const Text(
                  'Apply',
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _FullScreenSpotPhotoViewer extends StatefulWidget {
  final File file;

  const _FullScreenSpotPhotoViewer({required this.file});

  @override
  State<_FullScreenSpotPhotoViewer> createState() =>
      _FullScreenSpotPhotoViewerState();
}

class _FullScreenSpotPhotoViewerState
    extends State<_FullScreenSpotPhotoViewer> {
  final TransformationController _txController = TransformationController();
  TapDownDetails? _doubleTapDetails;

  @override
  void dispose() {
    _txController.dispose();
    super.dispose();
  }

  void _handleDoubleTap() {
    if (_txController.value != Matrix4.identity()) {
      _txController.value = Matrix4.identity();
      return;
    }
    final pos = _doubleTapDetails?.localPosition ?? Offset.zero;
    const scale = 2.5;
    _txController.value = Matrix4.identity()
      ..translateByDouble(-pos.dx * (scale - 1), -pos.dy * (scale - 1), 0, 1)
      ..scaleByDouble(scale, scale, 1, 1);
  }

  @override
  Widget build(BuildContext context) {
    final topInset = MediaQuery.paddingOf(context).top;
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              onDoubleTapDown: (d) => _doubleTapDetails = d,
              onDoubleTap: _handleDoubleTap,
              child: InteractiveViewer(
                transformationController: _txController,
                minScale: 1.0,
                maxScale: 4.5,
                child: Center(
                  child: Image.file(
                    widget.file,
                    fit: BoxFit.contain,
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            top: topInset + 12,
            right: 16,
            child: IconButton(
              onPressed: () => Navigator.pop(context),
              tooltip: 'Close viewer',
              style: IconButton.styleFrom(
                backgroundColor: Colors.white.withValues(alpha: 0.16),
              ),
              icon: const Icon(Icons.close_rounded, color: Colors.white),
            ),
          ),
        ],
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
