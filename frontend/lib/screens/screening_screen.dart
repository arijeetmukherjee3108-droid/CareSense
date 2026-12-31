import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PathMetric;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:frontend/core/api_constants.dart';
import 'package:frontend/core/app_routes.dart';
import 'package:frontend/core/home_palette.dart';
import 'package:frontend/services/history_service.dart';
import 'package:frontend/services/sync_service.dart';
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
      return 'Others';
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
  static const Color _researchBannerBg = Color(0xFFF4F5EA);
  static const int _minAge = 1;
  static const int _maxAge = 120;
  static const List<String> _genders = ['Male', 'Female', 'Others'];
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
  late final TextEditingController _ageController;
  late final FocusNode _ageFocusNode;

  Timer? _ageRepeatDelayTimer;
  Timer? _ageRepeatTimer;
  bool _didStartEntrance = false;

  File? _image;
  bool _isLoading = false;
  String _localization = 'abdomen';
  int _age = 30;
  String _gender = 'Male';

  // Health profile tracking for dynamic `From profile` / `Custom` badge.
  int? _profileAge;
  String? _profileGender;
  bool _userEditedAge = false;
  bool _userEditedGender = false;

  // Local micro-interaction states.
  bool _isAgeFocused = false;
  bool _isLocationSheetOpen = false;
  int _agePulseTick = 0;
  int _ctaPopTick = 0;

  bool get _reduceMotion =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  bool get _hasProfilePrefill => _profileAge != null || _profileGender != null;

  bool get _matchesProfile {
    if (!_hasProfilePrefill) return false;
    final ageMatches = _profileAge == null || _age == _profileAge;
    final genderMatches = _profileGender == null || _gender == _profileGender;
    return ageMatches && genderMatches;
  }

  bool get _isDetailsHighlighted => _isAgeFocused || _isLocationSheetOpen;

  @override
  void initState() {
    super.initState();
    _entranceController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 520),
    );
    _ageController = TextEditingController(text: '$_age');
    _ageFocusNode = FocusNode()..addListener(_handleAgeFocusChange);
    _prefillFromHealthProfile();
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
    _entranceController.dispose();
    _ageFocusNode.removeListener(_handleAgeFocusChange);
    _ageFocusNode.dispose();
    _ageController.dispose();
    super.dispose();
  }

  void _handleAgeFocusChange() {
    if (!mounted) return;
    final hasFocus = _ageFocusNode.hasFocus;
    if (_isAgeFocused != hasFocus) {
      setState(() => _isAgeFocused = hasFocus);
    }
    if (!hasFocus) {
      _commitAgeText(_ageController.text);
    }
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
    final text = '$clamped';
    setState(() {
      if (markUserEdited) _userEditedAge = true;
      if (pulse && clamped != _age) _agePulseTick++;
      _age = clamped;
      if (_ageController.text != text) {
        _ageController.value = TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: text.length),
        );
      }
    });
  }

  void _commitAgeText(String raw) {
    final parsed = int.tryParse(raw.trim());
    if (parsed == null) {
      final text = '$_age';
      _ageController.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
      return;
    }
    _setAge(parsed);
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

      if (ageFromProfile == null && genderFromProfile == null) return;

      setState(() {
        _profileAge = ageFromProfile;
        _profileGender = genderFromProfile;
        if (applyAge) {
          _age = ageFromProfile;
          final text = '$ageFromProfile';
          _ageController.value = TextEditingValue(
            text: text,
            selection: TextSelection.collapsed(offset: text.length),
          );
        }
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
      backgroundColor: _p.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (sheetContext) => SafeArea(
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
                'Upload spot photo',
                style: TextStyle(
                  color: _p.inkPrimary,
                  fontSize: 19,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.3,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Use a clear, well-lit close-up photo so the spot is easy to inspect.',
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

  Future<void> _analyzeImage() async {
    if (_image == null) return;
    _commitAgeText(_ageController.text);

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
          ? await widget.httpClient!.send(request)
          : await request.send();
      final respStr = await response.stream.bytesToString();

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
      if (mounted) {
        showCareSenseToast(
          context,
          'Network Error: $e',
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

  Widget _buildHeader(BuildContext context) {
    final topPadding = MediaQuery.paddingOf(context).top;
    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(10, topPadding + 8, 16, 14),
      decoration: BoxDecoration(
        color: _p.surface,
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(24)),
        border: Border(bottom: BorderSide(color: _p.border, width: 1)),
        boxShadow: [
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
            icon: Icon(Icons.arrow_back_rounded, color: _p.inkPrimary),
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
                    color: _p.inkPrimary,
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
                    color: _p.inkSecondary,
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
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: Colors.white,
                  shape: BoxShape.circle,
                  border: Border.all(color: _p.border),
                ),
                child: Icon(
                  Icons.history_rounded,
                  size: 20,
                  color: _p.inkPrimary,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildResearchNotice() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: _researchBannerBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _p.border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(
              Icons.science_outlined,
              size: 16,
              color: _p.accentDeep,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Research preview · Trained on HAM10000 dermoscopic images (not validated for phone photos).',
              style: TextStyle(
                color: _p.inkSecondary,
                fontSize: 12,
                height: 1.35,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showLocationPickerSheet() async {
    FocusScope.of(context).unfocus();
    setState(() => _isLocationSheetOpen = true);
    final maxHeight = MediaQuery.sizeOf(context).height * 0.5;
    try {
      await showModalBottomSheet<void>(
        context: context,
        backgroundColor: _p.surface,
        isScrollControlled: true,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        builder: (sheetContext) => SafeArea(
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
                    width: 38,
                    height: 4,
                    decoration: BoxDecoration(
                      color: _p.border,
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 10),
                  child: Text(
                    'Body Location',
                    style: TextStyle(
                      color: _p.inkPrimary,
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.2,
                    ),
                  ),
                ),
                Divider(height: 1, color: _p.border),
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
                    itemCount: _localizations.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 6),
                    itemBuilder: (_, index) {
                      final loc = _localizations[index];
                      final selected = loc == _localization;
                      return SquishyCard(
                        pressedScale: 0.985,
                        selectionHaptic: true,
                        onTap: () {
                          setState(() => _localization = loc);
                          Navigator.pop(sheetContext);
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 12,
                          ),
                          decoration: BoxDecoration(
                            color: selected ? _p.accentSoft : Colors.white,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: selected ? _p.accentDeep : _p.border,
                              width: selected ? 1.2 : 1,
                            ),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  _formatLocationLabel(loc),
                                  style: TextStyle(
                                    color: _p.inkPrimary,
                                    fontSize: 14.5,
                                    fontWeight: selected
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                  ),
                                ),
                              ),
                              if (selected)
                                Icon(
                                  Icons.check_rounded,
                                  size: 18,
                                  color: _p.accentDeep,
                                ),
                            ],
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
    } finally {
      if (mounted) {
        setState(() => _isLocationSheetOpen = false);
      }
    }
  }

  Widget _buildPhotoCard() {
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
                child: _buildEmptyPhotoState(),
              )
            : KeyedSubtree(
                key: ValueKey('photo-selected-${_image!.path}'),
                child: Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: _p.border),
                    boxShadow: [
                      BoxShadow(
                        color: _p.inkPrimary.withValues(alpha: 0.03),
                        blurRadius: 12,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: _buildSelectedPhotoState(),
                ),
              ),
      ),
    );
  }

  Widget _buildEmptyPhotoState() {
    void openPicker() {
      HapticFeedback.lightImpact();
      _showImageSourceSheet();
    }

    final illustration = Image.asset(
      'assets/images/skin_spot_upload.png',
      width: 60,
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
          Icons.add_a_photo_outlined,
          size: 28,
          color: _p.accentDeep,
        ),
      ),
    );

    return SquishyCard(
      pressedScale: 0.975,
      lightHaptic: true,
      onTap: openPicker,
      child: CustomPaint(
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
              _reduceMotion
                  ? illustration
                  : TweenAnimationBuilder<double>(
                      tween: Tween<double>(begin: 0.86, end: 1.0),
                      duration: const Duration(milliseconds: 420),
                      curve: Curves.easeOutBack,
                      builder: (_, value, child) {
                        return Opacity(
                          opacity: value.clamp(0.0, 1.0),
                          child: Transform.scale(scale: value, child: child),
                        );
                      },
                      child: illustration,
                    ),
              const SizedBox(height: 14),
              Text(
                'Upload spot photo',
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
              SquishyCard(
                pressedScale: 0.95,
                lightHaptic: true,
                onTap: openPicker,
                child: Container(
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
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSelectedPhotoState() {
    return Stack(
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: SizedBox(
            height: 190,
            width: double.infinity,
            child: Image.file(
              _image!,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => Container(
                color: _p.surface,
                alignment: Alignment.center,
                child: Icon(
                  Icons.broken_image_outlined,
                  size: 40,
                  color: _p.inkMuted,
                ),
              ),
            ),
          ),
        ),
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
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: _p.inkPrimary.withValues(alpha: 0.78),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.close_rounded,
                  size: 17,
                  color: _p.surface,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildProfileBadge() {
    Widget badge;
    if (!_hasProfilePrefill) {
      badge = const SizedBox.shrink(key: ValueKey('badge-none'));
    } else if (_matchesProfile) {
      badge = Container(
        key: const ValueKey('badge-profile'),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: _p.accentSoft,
          borderRadius: BorderRadius.circular(99),
        ),
        child: Text(
          'From profile',
          style: TextStyle(
            color: _p.accentDeep,
            fontSize: 11,
            fontWeight: FontWeight.w600,
          ),
        ),
      );
    } else {
      badge = Container(
        key: const ValueKey('badge-custom'),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: _researchBannerBg,
          borderRadius: BorderRadius.circular(99),
          border: Border.all(color: _p.border),
        ),
        child: Text(
          'Custom',
          style: TextStyle(
            color: _p.inkSecondary,
            fontSize: 11,
            fontWeight: FontWeight.w600,
          ),
        ),
      );
    }

    return AnimatedSwitcher(
      duration:
          _reduceMotion ? Duration.zero : const Duration(milliseconds: 200),
      switchInCurve: Curves.easeOutBack,
      switchOutCurve: Curves.easeInCubic,
      transitionBuilder: (child, animation) => FadeTransition(
        opacity: animation,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.88, end: 1.0).animate(animation),
          child: child,
        ),
      ),
      child: badge,
    );
  }

  Widget _buildSpotDetailsCard() {
    final canDecrement = _age > _minAge;
    final canIncrement = _age < _maxAge;
    final animDuration =
        _reduceMotion ? Duration.zero : const Duration(milliseconds: 200);

    return SquishyCard(
      pressedScale: 0.986,
      child: AnimatedContainer(
        duration: animDuration,
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(
            color: _isDetailsHighlighted
                ? _p.accentDeep.withValues(alpha: 0.65)
                : _p.border,
            width: _isDetailsHighlighted ? 1.25 : 1.0,
          ),
          boxShadow: [
            BoxShadow(
              color: _p.inkPrimary.withValues(
                alpha: _isDetailsHighlighted ? 0.065 : 0.03,
              ),
              blurRadius: _isDetailsHighlighted ? 16 : 12,
              offset: Offset(0, _isDetailsHighlighted ? 6 : 4),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Spot Details',
                      style: TextStyle(
                        color: _p.inkPrimary,
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.2,
                      ),
                    ),
                  ),
                  _buildProfileBadge(),
                ],
              ),
              const SizedBox(height: 18),

              // Age numeric stepper control
              Row(
                children: [
                  Text(
                    'Age',
                    style: TextStyle(
                      color: _p.inkPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const Spacer(),
                  SquishExclusion(
                    child: AnimatedContainer(
                      duration: animDuration,
                      curve: Curves.easeOutCubic,
                      height: 42,
                      decoration: BoxDecoration(
                        color: _isAgeFocused ? Colors.white : _p.surface,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: _isAgeFocused ? _p.accentDeep : _p.border,
                          width: _isAgeFocused ? 1.3 : 1.0,
                        ),
                        boxShadow: _isAgeFocused
                            ? [
                                BoxShadow(
                                  color: _p.accentDeep.withValues(alpha: 0.12),
                                  blurRadius: 8,
                                  offset: const Offset(0, 2),
                                ),
                              ]
                            : const [],
                      ),
                      child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Listener(
                          onPointerDown: (_) {
                            if (canDecrement) _startAgeRepeat(-1);
                          },
                          onPointerUp: (_) => _stopAgeRepeat(),
                          onPointerCancel: (_) => _stopAgeRepeat(),
                          child: SquishyCard(
                            pressedScale: 0.9,
                            enableSquish: canDecrement,
                            selectionHaptic: true,
                            onTap: canDecrement
                                ? () => _setAge(_age - 1, pulse: true)
                                : null,
                            child: Tooltip(
                              message: 'Decrease age',
                              child: SizedBox(
                                width: 38,
                                height: 42,
                                child: Icon(
                                  Icons.remove_rounded,
                                  size: 18,
                                  color:
                                      canDecrement ? _p.inkPrimary : _p.inkMuted,
                                ),
                              ),
                            ),
                          ),
                        ),
                        SizedBox(
                          width: 38,
                          child: TweenAnimationBuilder<double>(
                            key: ValueKey('age-pulse-$_agePulseTick'),
                            tween: Tween<double>(
                              begin: _agePulseTick > 0 && !_reduceMotion
                                  ? 1.14
                                  : 1.0,
                              end: 1.0,
                            ),
                            duration: const Duration(milliseconds: 170),
                            curve: Curves.easeOutBack,
                            builder: (_, scale, child) => Transform.scale(
                              scale: scale,
                              child: child,
                            ),
                            child: TextField(
                              controller: _ageController,
                              focusNode: _ageFocusNode,
                              keyboardType: TextInputType.number,
                              textAlign: TextAlign.center,
                              maxLength: 3,
                              textInputAction: TextInputAction.done,
                              inputFormatters: [
                                FilteringTextInputFormatter.digitsOnly,
                              ],
                              style: TextStyle(
                                color: _p.inkPrimary,
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                              ),
                              decoration: const InputDecoration(
                                counterText: '',
                                isDense: true,
                                contentPadding:
                                    EdgeInsets.symmetric(vertical: 10),
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                                filled: false,
                              ),
                              onSubmitted: _commitAgeText,
                            ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.only(right: 4),
                          child: Text(
                            'yrs',
                            style: TextStyle(
                              color: _p.inkSecondary,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        Listener(
                          onPointerDown: (_) {
                            if (canIncrement) _startAgeRepeat(1);
                          },
                          onPointerUp: (_) => _stopAgeRepeat(),
                          onPointerCancel: (_) => _stopAgeRepeat(),
                          child: SquishyCard(
                            pressedScale: 0.9,
                            enableSquish: canIncrement,
                            selectionHaptic: true,
                            onTap: canIncrement
                                ? () => _setAge(_age + 1, pulse: true)
                                : null,
                            child: Tooltip(
                              message: 'Increase age',
                              child: SizedBox(
                                width: 38,
                                height: 42,
                                child: Icon(
                                  Icons.add_rounded,
                                  size: 18,
                                  color:
                                      canIncrement ? _p.inkPrimary : _p.inkMuted,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),

              // Gender control
              Text(
                'Gender',
                style: TextStyle(
                  color: _p.inkPrimary,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 10),
              SquishExclusion(
                child: Row(
                  children: List.generate(_genders.length, (i) {
                    final g = _genders[i];
                    final selected = _gender == g;
                    return Expanded(
                      child: Padding(
                        padding: EdgeInsets.only(
                          right: i < _genders.length - 1 ? 8 : 0,
                        ),
                        child: SquishyCard(
                          pressedScale: 0.95,
                          selectionHaptic: true,
                          onTap: () {
                            setState(() {
                              _userEditedGender = true;
                              _gender = g;
                            });
                          },
                          child: AnimatedContainer(
                            duration: animDuration,
                            curve: Curves.easeOutCubic,
                            height: 42,
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            decoration: BoxDecoration(
                              color: selected ? _p.inkPrimary : _p.surface,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: selected ? _p.inkPrimary : _p.border,
                              ),
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                AnimatedSize(
                                  duration: _reduceMotion
                                      ? Duration.zero
                                      : const Duration(milliseconds: 180),
                                  curve: Curves.easeOutCubic,
                                  child: AnimatedScale(
                                    scale: selected ? 1.0 : 0.0,
                                    duration: _reduceMotion
                                        ? Duration.zero
                                        : const Duration(milliseconds: 180),
                                    curve: Curves.easeOutBack,
                                    child: selected
                                        ? Padding(
                                            padding:
                                                const EdgeInsets.only(right: 4),
                                            child: Icon(
                                              Icons.check_rounded,
                                              size: 14,
                                              color: _p.surface,
                                            ),
                                          )
                                        : const SizedBox.shrink(),
                                  ),
                                ),
                                Flexible(
                                  child: Text(
                                    g,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color:
                                          selected ? _p.surface : _p.inkPrimary,
                                      fontSize: 13,
                                      fontWeight: selected
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  }),
                ),
              ),
              const SizedBox(height: 18),

              // Body Location picker
              Text(
                'Body Location',
                style: TextStyle(
                  color: _p.inkPrimary,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              SquishExclusion(
                child: SquishyCard(
                  pressedScale: 0.98,
                  selectionHaptic: true,
                  onTap: _showLocationPickerSheet,
                  child: AnimatedContainer(
                    duration: animDuration,
                    curve: Curves.easeOutCubic,
                    height: 48,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    decoration: BoxDecoration(
                      color: _isLocationSheetOpen ? Colors.white : _p.surface,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: _isLocationSheetOpen ? _p.accentDeep : _p.border,
                        width: _isLocationSheetOpen ? 1.25 : 1.0,
                      ),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: ClipRect(
                            child: AnimatedSwitcher(
                              duration: _reduceMotion
                                  ? Duration.zero
                                  : const Duration(milliseconds: 180),
                              switchInCurve: Curves.easeOutCubic,
                              switchOutCurve: Curves.easeInCubic,
                              layoutBuilder: (currentChild, previousChildren) =>
                                  Stack(
                                alignment: Alignment.centerLeft,
                                children: [
                                  ...previousChildren,
                                  ?currentChild,
                                ],
                              ),
                              transitionBuilder: (child, animation) =>
                                  FadeTransition(
                                opacity: animation,
                                child: SlideTransition(
                                  position: Tween<Offset>(
                                    begin: const Offset(0, 0.25),
                                    end: Offset.zero,
                                  ).animate(animation),
                                  child: child,
                                ),
                              ),
                              child: Text(
                                _formatLocationLabel(_localization),
                                key: ValueKey('loc-$_localization'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: _p.inkPrimary,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                        ),
                        AnimatedRotation(
                          turns: _isLocationSheetOpen ? 0.5 : 0.0,
                          duration: animDuration,
                          curve: Curves.easeOutCubic,
                          child: Icon(
                            Icons.keyboard_arrow_down_rounded,
                            color: _isLocationSheetOpen
                                ? _p.accentDeep
                                : _p.inkSecondary,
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

  Widget _buildStickyBottomBar() {
    final enabled = !_isLoading && _image != null;
    final activeVisual = _isLoading || enabled;
    final buttonBg = activeVisual ? _p.inkPrimary : _p.border;
    final buttonFg = activeVisual ? _p.surface : _p.inkSecondary;

    final buttonBody = AnimatedContainer(
      duration:
          _reduceMotion ? Duration.zero : const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      height: 52,
      decoration: BoxDecoration(
        color: buttonBg,
        borderRadius: BorderRadius.circular(16),
        boxShadow: activeVisual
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
              ? Row(
                  key: const ValueKey('cta-loading'),
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: _p.surface,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      'Analyzing spot...',
                      style: TextStyle(
                        color: _p.surface,
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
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
                    fontWeight: FontWeight.w700,
                  ),
                ),
        ),
      ),
    );

    return Container(
      decoration: BoxDecoration(
        color: _p.surface,
        border: Border(top: BorderSide(color: _p.border, width: 1)),
        boxShadow: [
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
                    color: _p.inkSecondary,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      'Informational only — not a medical diagnosis. Consult a doctor.',
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: _p.inkSecondary,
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
                physics: const ClampingScrollPhysics(
                  parent: AlwaysScrollableScrollPhysics(),
                ),
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildStaggeredBlock(
                      index: 0,
                      child: _buildResearchNotice(),
                    ),
                    const SizedBox(height: 14),
                    _buildStaggeredBlock(
                      index: 1,
                      child: _buildPhotoCard(),
                    ),
                    const SizedBox(height: 14),
                    _buildStaggeredBlock(
                      index: 2,
                      child: _buildSpotDetailsCard(),
                    ),
                  ],
                ),
              ),
            ),
            _buildStaggeredBlock(
              index: 3,
              slideY: 0.16,
              child: _buildStickyBottomBar(),
            ),
          ],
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
