import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:frontend/core/api_constants.dart';
import 'package:frontend/core/home_palette.dart';
import 'package:frontend/widgets/care_sense_toast.dart';
import 'package:frontend/core/user_storage.dart';
import 'package:frontend/services/notification_service.dart';
import 'package:frontend/services/sync_service.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class _ChatMessage {
  final int id;
  final String sender;
  final String text;
  final List<Map<String, String>> sources;
  final List<String> followUps;
  final bool isUrgent;
  final bool usedMedsContext;
  final bool usedSkinContext;

  const _ChatMessage({
    required this.id,
    required this.sender,
    required this.text,
    this.sources = const [],
    this.followUps = const [],
    this.isUrgent = false,
    this.usedMedsContext = false,
    this.usedSkinContext = false,
  });
}

class AIFirstAidScreen extends StatefulWidget {
  final String? initialPrompt;
  final String? initialCategory;
  final Map<String, dynamic>? screeningContext;
  final bool attachMedsByDefault;
  final int requestToken;
  final int refreshToken;
  final http.Client? httpClient;
  final GlobalKey? filterBarKey;
  final GlobalKey? chatInputKey;
  final GlobalKey? myMedsToggleKey;

  const AIFirstAidScreen({
    super.key,
    this.initialPrompt,
    this.initialCategory,
    this.screeningContext,
    this.attachMedsByDefault = false,
    this.requestToken = 0,
    this.refreshToken = 0,
    this.httpClient,
    this.filterBarKey,
    this.chatInputKey,
    this.myMedsToggleKey,
  });

  @override
  State<AIFirstAidScreen> createState() => _AIFirstAidScreenState();
}

/// Builds dynamic default chat starter suggestions based on the user's saved
/// active medications, always placing exactly one skin lesion screening
/// question as the very last item.
List<String> buildDefaultChatSuggestions(List<dynamic> savedMeds) {
  const String skinScreeningQuestion =
      'How does the skin lesion screening work?';

  final List<String> names = [];
  final Set<String> seen = {};
  for (final raw in savedMeds) {
    if (raw is! Map) continue;
    final name = (raw['name'] ?? '').toString().trim();
    if (name.isEmpty) continue;
    if (seen.add(name.toLowerCase())) {
      names.add(name);
    }
  }

  if (names.isNotEmpty) {
    final firstMed = names.first;
    final secondMed = names.length >= 2 ? names[1] : null;
    return [
      'What should I know about taking $firstMed?',
      secondMed != null
          ? 'How should I time $firstMed and $secondMed with meals?'
          : 'Common side effects of $firstMed?',
      'What should I do if I miss a dose of $firstMed?',
      'Any precautions to keep in mind for my saved medicines?',
      skinScreeningQuestion,
    ];
  }

  return const [
    'Basic home care for a mild fever or cold?',
    'When should I see a doctor for a headache or body ache?',
    'Safe tips for taking common over-the-counter medicines?',
    'How to stay hydrated and recover faster from a stomach upset?',
    skinScreeningQuestion,
  ];
}

class _AIFirstAidScreenState extends State<AIFirstAidScreen>
    with AutomaticKeepAliveClientMixin {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _inputFocusNode = FocusNode();
  final ScrollController _scrollController = ScrollController();
  final List<_ChatMessage> _messages = [];

  @override
  bool get wantKeepAlive => true;

  int _nextMessageId = 0;
  bool _hasText = false;
  bool _isFocused = false;
  bool _isLoading = false;
  bool _showSuggestionsBar = true;
  double _scrollDeltaAccumulator = 0.0;
  bool _includeMeds = false;
  String? _selectedCategory; // null = All, 'dermatology', 'medication'
  Map<String, dynamic>? _screeningContext;
  List<Map<String, dynamic>> _activeMeds = [];
  final Set<int> _expandedSourceMessageIds = {};
  int _lastHandledRequestToken = -1;

  @override
  void initState() {
    super.initState();
    _selectedCategory = _normalizeCategory(widget.initialCategory);
    _screeningContext = widget.screeningContext != null
        ? Map<String, dynamic>.from(widget.screeningContext!)
        : null;
    _includeMeds = widget.attachMedsByDefault;
    if (_screeningContext != null &&
        _screeningContext!.isNotEmpty &&
        _includeMeds &&
        _selectedCategory == 'medication') {
      _selectedCategory = null;
    }
    _lastHandledRequestToken = widget.requestToken;

    _controller.addListener(_onTextChanged);
    _inputFocusNode.addListener(_onFocusChanged);
    UserStorage.accountChangedTick.addListener(_onAccountChanged);

    _initializeWelcomeMessage();
    _loadActiveMedications().then((_) {
      if (mounted &&
          widget.initialPrompt != null &&
          widget.initialPrompt!.trim().isNotEmpty) {
        _sendMessage(overrideText: widget.initialPrompt!.trim());
      }
    });
  }

  @override
  void didUpdateWidget(covariant AIFirstAidScreen oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (widget.refreshToken != oldWidget.refreshToken) {
      _loadActiveMedications();
    }

    if (widget.requestToken != _lastHandledRequestToken) {
      _lastHandledRequestToken = widget.requestToken;
      setState(() {
        _selectedCategory = _normalizeCategory(widget.initialCategory);
        _screeningContext = widget.screeningContext != null
            ? Map<String, dynamic>.from(widget.screeningContext!)
            : null;
        _includeMeds = widget.attachMedsByDefault;
        if (_screeningContext != null &&
            _screeningContext!.isNotEmpty &&
            _includeMeds &&
            _selectedCategory == 'medication') {
          _selectedCategory = null;
        }
      });

      final String? prompt = widget.initialPrompt?.trim();
      _loadActiveMedications().then((_) {
        if (mounted && prompt != null && prompt.isNotEmpty) {
          _sendMessage(overrideText: prompt);
        }
      });
    }
  }

  void _onAccountChanged() {
    if (!mounted) return;
    setState(() {
      _messages.clear();
      _activeMeds = [];
      _screeningContext = null;
      _expandedSourceMessageIds.clear();
      _initializeWelcomeMessage();
    });
    _loadActiveMedications();
  }

  @override
  void dispose() {
    UserStorage.accountChangedTick.removeListener(_onAccountChanged);
    _controller.removeListener(_onTextChanged);
    _inputFocusNode.removeListener(_onFocusChanged);
    _controller.dispose();
    _inputFocusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _onTextChanged() {
    final hasText = _controller.text.trim().isNotEmpty;
    if (hasText != _hasText && mounted) {
      setState(() => _hasText = hasText);
    }
  }

  void _onFocusChanged() {
    final focused = _inputFocusNode.hasFocus;
    if (focused != _isFocused && mounted) {
      setState(() => _isFocused = focused);
    }
  }

  String? _normalizeCategory(String? raw) {
    if (raw == null) return null;
    final lower = raw.trim().toLowerCase();
    if (lower == 'dermatology' || lower == 'medication') return lower;
    return null;
  }

  void _initializeWelcomeMessage() {
    String firstName = 'there';
    try {
      final user = FirebaseAuth.instance.currentUser;
      firstName = user?.displayName?.split(' ').first ?? 'there';
    } catch (_) {
      // Safe fallback if Firebase is not initialized (e.g., widget tests).
    }

    _messages.add(
      _ChatMessage(
        id: ++_nextMessageId,
        sender: 'ai',
        text:
            'Hello $firstName!\n\nI am your CareSense AI Assistant for dermatology screening education '
            'and prescription/medication support. I answer using CareSense\'s curated knowledge base '
            'and any context you choose to share.\n\nHow can I help you today?',
      ),
    );
  }

  Future<void> _toggleMedsContext() async {
    final nextSelected = !_includeMeds;
    final active = await _loadActiveMedications();
    if (!mounted) return;
    if (nextSelected && active.isEmpty) {
      setState(() => _includeMeds = false);
      showCareSenseToast(
        context,
        'No active saved medications found. Add meds in the Meds tab.',
        aboveBottomNav: true,
      );
      return;
    }
    setState(() {
      _includeMeds = nextSelected;
      if (nextSelected && _selectedCategory == 'dermatology') {
        _selectedCategory = null;
      }
    });
  }

  Future<List<Map<String, dynamic>>> _loadActiveMedications() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      try {
        await prefs.reload();
      } catch (_) {}
      final String medsJson =
          prefs.getString(UserStorage.key('saved_medications')) ?? '[]';
      final dynamic decoded = jsonDecode(medsJson);
      if (decoded is! List) {
        if (mounted) {
          setState(() {
            _activeMeds = [];
          });
        }
        return [];
      }

      final DateTime now = DateTime.now();
      final DateTime today = DateTime(now.year, now.month, now.day);
      final List<Map<String, dynamic>> active = [];

      for (final raw in decoded) {
        if (raw is! Map) continue;
        final med = NotificationService.normalizeMedication(raw);
        final int? duration = med['duration_days'] is int
            ? med['duration_days'] as int
            : NotificationService.parseNullableDurationDays(
                med['duration_days'],
              );

        final String? startStr = med['start_date']?.toString();
        if (duration != null &&
            duration > 0 &&
            startStr != null &&
            startStr.isNotEmpty) {
          final parsed = DateTime.tryParse(startStr);
          if (parsed != null) {
            final localStart = parsed.toLocal();
            final startDay =
                DateTime(localStart.year, localStart.month, localStart.day);
            final endDay = startDay.add(Duration(days: duration - 1));
            if (today.isAfter(endDay)) {
              continue; // Expired course
            }
          }
        }
        active.add(med);
      }

      if (mounted) {
        setState(() {
          _activeMeds = active;
        });
      }
      return active;
    } catch (_) {
      if (mounted) {
        setState(() {
          _activeMeds = [];
        });
      }
      return [];
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  List<Map<String, String>> _parseSources(dynamic rawSources) {
    if (rawSources is! List) return const [];
    final List<Map<String, String>> parsed = [];
    for (final item in rawSources) {
      if (item is Map) {
        final title = (item['title'] ?? '').toString().trim();
        final category = (item['category'] ?? '').toString().trim();
        final sourceFile = (item['source_file'] ?? '').toString().trim();
        if (title.isNotEmpty) {
          parsed.add({
            'title': title,
            'category': category,
            'source_file': sourceFile,
          });
        }
      }
    }
    return parsed;
  }

  String _formatScreeningChipLabel(Map<String, dynamic> ctx) {
    final rawClass =
        (ctx['predicted_class'] ?? ctx['prediction'] ?? '').toString().trim();
    final classLabel =
        rawClass.isNotEmpty ? rawClass.toUpperCase() : 'Screening';
    final dynamic rawConf = ctx['confidence'];
    if (rawConf is num) {
      final pct = rawConf <= 1.0 ? rawConf * 100 : rawConf.toDouble();
      final formatted = pct % 1 == 0
          ? pct.toStringAsFixed(0)
          : pct.toStringAsFixed(1);
      return 'Context: $classLabel ($formatted%)';
    }
    return 'Context: $classLabel';
  }

  List<String> _parseFollowUps(dynamic rawFollowUps) {
    if (rawFollowUps is! List) return const [];
    final List<String> cleaned = [];
    final Set<String> seen = {};
    for (final item in rawFollowUps) {
      if (item is! String) continue;
      final q = item.trim();
      if (q.isEmpty) continue;
      final key = q.toLowerCase();
      if (seen.add(key)) {
        cleaned.add(q);
      }
      if (cleaned.length >= 3) break;
    }
    return cleaned;
  }

  List<Map<String, String>> _buildHistoryPayload({
    required bool useMedsContext,
    required bool useSkinContext,
  }) {
    // Exclude the static welcome message at index 0.
    if (_messages.length <= 1) return const [];
    final conversation = _messages
        .sublist(1)
        .where((m) => useMedsContext || !m.usedMedsContext)
        .where((m) => useSkinContext || !m.usedSkinContext)
        .toList();
    if (conversation.isEmpty) return const [];
    final recent = conversation.length > 6
        ? conversation.sublist(conversation.length - 6)
        : conversation;
    return recent
        .map((m) => {
              'role': m.sender == 'user' ? 'user' : 'assistant',
              'text': m.text,
            })
        .toList();
  }

  Future<void> _sendMessage({String? overrideText}) async {
    final text = (overrideText ?? _controller.text).trim();
    if (text.isEmpty || _isLoading) return;

    final bool useMedsThisTurn = _includeMeds;
    final Map<String, dynamic>? skinContextThisTurn =
        (_screeningContext != null && _screeningContext!.isNotEmpty)
            ? Map<String, dynamic>.from(_screeningContext!)
            : null;
    final bool useSkinThisTurn = skinContextThisTurn != null;

    // Build history before appending the new user message, filtering out
    // meds-context or skin-context turns whenever the toggle/chip is OFF.
    final historyPayload = _buildHistoryPayload(
      useMedsContext: useMedsThisTurn,
      useSkinContext: useSkinThisTurn,
    );

    setState(() {
      _messages.add(
        _ChatMessage(
          id: ++_nextMessageId,
          sender: 'user',
          text: text,
          usedMedsContext: useMedsThisTurn,
          usedSkinContext: useSkinThisTurn,
        ),
      );
      _isLoading = true;
    });
    if (overrideText == null) {
      _controller.clear();
    }
    _scrollToBottom();

    List<Map<String, dynamic>> medsPayload = const [];
    Map<String, dynamic>? profilePayload;
    if (useMedsThisTurn) {
      final active = await _loadActiveMedications();
      if (active.isNotEmpty) {
        medsPayload = active
            .map(
              (m) => {
                'id': m['id'],
                'name': m['name'],
                'dosage': m['dosage'],
                'schedule_type': m['schedule_type'],
                'is_sos': m['schedule_type'] == 'as_needed',
                'slot_doses': m['slot_doses'],
                'slot_times': m['slot_times'],
                'meal_timing': m['meal_timing'],
                'duration_days': m['duration_days'],
                'start_date': m['start_date'],
              },
            )
            .toList();
      }
      try {
        final localProfile = await SyncService.loadLocalProfile();
        final rawAllergies = localProfile['drug_allergies'];
        final rawConditions = localProfile['health_conditions'];
        final allergies = rawAllergies is List
            ? rawAllergies
                .map((e) => e.toString().trim())
                .where((e) => e.isNotEmpty && e.toLowerCase() != 'none')
                .toList()
            : <String>[];
        final conditions = rawConditions is List
            ? rawConditions
                .map((e) => e.toString().trim())
                .where((e) => e.isNotEmpty && e.toLowerCase() != 'none')
                .toList()
            : <String>[];
        if (allergies.isNotEmpty || conditions.isNotEmpty) {
          profilePayload = {
            if (allergies.isNotEmpty) 'drug_allergies': allergies,
            if (conditions.isNotEmpty) 'health_conditions': conditions,
          };
        }
      } catch (_) {}
    }

    final Map<String, dynamic> payload = {
      'message': text,
      'include_medications': useMedsThisTurn,
      'medications_context': useMedsThisTurn ? medsPayload : const [],
    };
    if (historyPayload.isNotEmpty) {
      payload['history'] = historyPayload;
    }
    if (_selectedCategory != null) {
      payload['category'] = _selectedCategory;
    }
    if (skinContextThisTurn != null) {
      payload['skin_context'] = skinContextThisTurn;
    }
    if (useMedsThisTurn && profilePayload != null && profilePayload.isNotEmpty) {
      payload['profile_context'] = profilePayload;
    }

    if (kDebugMode) {
      debugPrint(
        '[Chat] useMeds=$useMedsThisTurn, medsCount=${medsPayload.length}, '
        'names=${medsPayload.map((m) => m['name']).toList()}',
      );
    }

    try {
      final client = widget.httpClient;
      final uri = Uri.parse(ApiConstants.chatEndpoint);
      final headers = {
        'Content-Type': 'application/json',
        'X-Pinggy-No-Screen': 'true',
        'User-Agent': 'CareSenseApp/1.0',
      };
      final body = jsonEncode(payload);
      final response = client != null
          ? await client
              .post(uri, headers: headers, body: body)
              .timeout(ApiConstants.mlTimeout)
          : await http
              .post(uri, headers: headers, body: body)
              .timeout(ApiConstants.mlTimeout);

      if (!mounted) return;
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        final String replyText = (data is Map
                ? (data['reply'] ?? data['response'] ?? 'No response returned.')
                : 'No response returned.')
            .toString();
        final List<Map<String, String>> sources =
            data is Map ? _parseSources(data['sources']) : const [];
        final List<String> followUps =
            data is Map ? _parseFollowUps(data['follow_ups']) : const [];
        final bool isUrgent = data is Map && data['is_urgent'] == true;

        setState(() {
          _showSuggestionsBar = true;
          _messages.add(
            _ChatMessage(
              id: ++_nextMessageId,
              sender: 'ai',
              text: replyText,
              sources: sources,
              followUps: followUps,
              isUrgent: isUrgent,
              usedMedsContext: useMedsThisTurn,
              usedSkinContext: useSkinThisTurn,
            ),
          );
        });
      } else {
        String errMsg = 'Sorry, I am having trouble connecting to the server.';
        try {
          final data = jsonDecode(response.body);
          if (data is Map && data['detail'] != null) {
            errMsg = data['detail'].toString();
          }
        } catch (_) {}
        setState(() {
          _messages.add(
            _ChatMessage(
              id: ++_nextMessageId,
              sender: 'ai',
              text: errMsg,
              usedMedsContext: useMedsThisTurn,
              usedSkinContext: useSkinThisTurn,
            ),
          );
        });
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _messages.add(
          _ChatMessage(
            id: ++_nextMessageId,
            sender: 'ai',
            text: 'Network error. Please check your connection and backend URL.',
            usedMedsContext: useMedsThisTurn,
            usedSkinContext: useSkinThisTurn,
          ),
        );
      });
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
      _scrollToBottom();
    }
  }

  String get _currentScopeValue => _selectedCategory ?? 'all';

  String get _currentScopeLabel {
    switch (_selectedCategory) {
      case 'dermatology':
        return 'Dermatology';
      case 'medication':
        return 'Medications';
      default:
        return 'All topics';
    }
  }

  Widget _buildHeader(BuildContext context, bool isDark) {
    const lightP = HomePalette.sageWellness;
    final headerBg = isDark ? const Color(0xFF18191F) : lightP.surface;
    final dividerColor =
        isDark ? const Color(0xFF2A2D3A) : lightP.border;
    final bool isFiltered = _selectedCategory != null;
    final Color pillBg =
        isDark ? const Color(0xFF22242E) : lightP.accentSoft;
    final Color pillBorder = isDark
        ? (isFiltered ? const Color(0xFF265C40) : const Color(0xFF343848))
        : lightP.border;
    final Color pillFg =
        isDark ? const Color(0xFFD4D6E0) : lightP.inkPrimary;
    final Color dotColor =
        isDark ? const Color(0xFF4ADE80) : lightP.accentDeep;

    return Container(
      decoration: BoxDecoration(
        color: headerBg,
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(24)),
        border: Border(bottom: BorderSide(color: dividerColor, width: 1)),
        boxShadow: [
          BoxShadow(
            color: isDark
                ? const Color(0x33000000)
                : lightP.inkPrimary.withValues(alpha: 0.045),
            blurRadius: isDark ? 8 : 14,
            offset: Offset(0, isDark ? 2 : 4),
          ),
        ],
      ),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 16, 14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Text(
                  'CareSense AI',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: isDark ? Colors.white : lightP.inkPrimary,
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.3,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              PopupMenuButton<String>(
            key: widget.filterBarKey,
            tooltip: 'Select chat context',
            position: PopupMenuPosition.under,
            offset: const Offset(0, 6),
            elevation: isDark ? 10 : 4,
            color: isDark ? const Color(0xFF1C1E26) : Colors.white,
            surfaceTintColor: Colors.transparent,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(
                color: isDark
                    ? const Color(0xFF2E3140)
                    : const Color(0xFFE2E0D6),
              ),
            ),
            onSelected: (value) {
              HapticFeedback.selectionClick();
              setState(() {
                _selectedCategory = value == 'all' ? null : value;
              });
            },
            itemBuilder: (menuCtx) {
              final menuDark =
                  Theme.of(menuCtx).brightness == Brightness.dark;
              final titleColor =
                  menuDark ? const Color(0xFFF2F3F7) : const Color(0xFF14161B);
              final subColor =
                  menuDark ? const Color(0xFF8E91A0) : const Color(0xFF6E717C);
              final checkColor =
                  menuDark ? const Color(0xFF4ADE80) : const Color(0xFF1F6E43);

              PopupMenuItem<String> buildOption({
                required String value,
                required String title,
                required String subtitle,
              }) {
                final selected = _currentScopeValue == value;
                return PopupMenuItem<String>(
                  value: value,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title,
                              style: TextStyle(
                                color: titleColor,
                                fontSize: 13.5,
                                fontWeight: selected
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                              ),
                            ),
                            const SizedBox(height: 1),
                            Text(
                              subtitle,
                              style: TextStyle(
                                color: subColor,
                                fontSize: 11.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      SizedBox(
                        width: 16,
                        child: selected
                            ? Icon(
                                Icons.check_rounded,
                                size: 16,
                                color: checkColor,
                              )
                            : null,
                      ),
                    ],
                  ),
                );
              }

              return [
                buildOption(
                  value: 'all',
                  title: 'All topics',
                  subtitle: 'Skin & medication knowledge',
                ),
                buildOption(
                  value: 'dermatology',
                  title: 'Dermatology',
                  subtitle: 'Focus on skin spots & care',
                ),
                buildOption(
                  value: 'medication',
                  title: 'Medications',
                  subtitle: 'Focus on dosages & prescriptions',
                ),
              ];
            },
            child: Container(
              height: 32,
              padding: const EdgeInsets.symmetric(horizontal: 11),
              decoration: BoxDecoration(
                color: pillBg,
                borderRadius: BorderRadius.circular(99),
                border: Border.all(color: pillBorder, width: 1),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (isFiltered) ...[
                    Container(
                      width: 5,
                      height: 5,
                      decoration: BoxDecoration(
                        color: dotColor,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  Text(
                    _currentScopeLabel,
                    style: TextStyle(
                      color: pillFg,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 16,
                    color: pillFg,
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

  bool _handleChatScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0 || notification.metrics.axis != Axis.vertical) {
      return false;
    }

    final metrics = notification.metrics;
    if (metrics.maxScrollExtent <= 0) {
      _scrollDeltaAccumulator = 0.0;
      if (!_showSuggestionsBar && mounted) {
        setState(() => _showSuggestionsBar = true);
      }
      return false;
    }

    if (metrics.maxScrollExtent - metrics.pixels <= 20.0) {
      _scrollDeltaAccumulator = 0.0;
      if (!_showSuggestionsBar && mounted) {
        setState(() => _showSuggestionsBar = true);
      }
      return false;
    }

    if (notification is ScrollUpdateNotification &&
        notification.dragDetails != null) {
      final delta = notification.scrollDelta ?? 0.0;
      if (delta == 0.0) return false;

      if ((delta > 0 && _scrollDeltaAccumulator < 0) ||
          (delta < 0 && _scrollDeltaAccumulator > 0)) {
        _scrollDeltaAccumulator = 0.0;
      }
      _scrollDeltaAccumulator += delta;

      if (_scrollDeltaAccumulator <= -10.0) {
        _scrollDeltaAccumulator = 0.0;
        if (_showSuggestionsBar && mounted) {
          setState(() => _showSuggestionsBar = false);
        }
      } else if (_scrollDeltaAccumulator >= 10.0) {
        _scrollDeltaAccumulator = 0.0;
        if (!_showSuggestionsBar && mounted) {
          setState(() => _showSuggestionsBar = true);
        }
      }
    }
    return false;
  }

  Widget _buildFollowUpChips(bool isDark) {
    final hasUserMessage = _messages.any((m) => m.sender == 'user');
    final List<String> chips;
    if (_isLoading) {
      chips = const [];
    } else if (!hasUserMessage) {
      chips = buildDefaultChatSuggestions(
        _includeMeds ? _activeMeds : const [],
      );
    } else if (_messages.isNotEmpty && _messages.last.sender == 'ai') {
      chips = _messages.last.followUps;
    } else {
      chips = const [];
    }

    final bool visible = _showSuggestionsBar && !_hasText && chips.isNotEmpty;

    return IgnorePointer(
      ignoring: !visible,
      child: ClipRect(
        child: AnimatedSize(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          alignment: Alignment.bottomCenter,
          child: AnimatedOpacity(
            opacity: visible ? 1.0 : 0.0,
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            child: !visible
                ? const SizedBox.shrink(key: ValueKey('followups-empty'))
                : Padding(
                    key: ValueKey('followups-${chips.join("|")}'),
                    padding: const EdgeInsets.only(bottom: 8),
                    child: SizedBox(
                      height: 34,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        physics: const BouncingScrollPhysics(
                          parent: AlwaysScrollableScrollPhysics(),
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        itemCount: chips.length,
                        separatorBuilder: (_, _) => const SizedBox(width: 8),
                        itemBuilder: (context, index) {
                          final prompt = chips[index];
                          return _SpringyChatTap(
                            pressedScale: 0.96,
                            onTap: () => _sendMessage(overrideText: prompt),
                            child: Container(
                              alignment: Alignment.center,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 13,
                              ),
                              decoration: BoxDecoration(
                                color: isDark
                                    ? const Color(0xFF181920)
                                    : Colors.white,
                                borderRadius: BorderRadius.circular(99),
                                border: Border.all(
                                  color: isDark
                                      ? const Color(0xFF262832)
                                      : const Color(0xFFE2E0D6),
                                ),
                              ),
                              child: Text(
                                prompt,
                                maxLines: 1,
                                softWrap: false,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: isDark
                                      ? const Color(0xFFC8CAD6)
                                      : const Color(0xFF2A2E2C),
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  Widget _buildEditorialBodyText(String text, bool isDark) {
    final baseStyle = TextStyle(
      color: isDark ? const Color(0xFFECEEF4) : const Color(0xFF1C201E),
      fontSize: 15.5,
      height: 1.55,
    );
    final boldStyle = baseStyle.copyWith(
      color: isDark ? Colors.white : const Color(0xFF121614),
      fontWeight: FontWeight.w700,
    );
    final pattern = RegExp(r'\*\*(.+?)\*\*');
    if (!pattern.hasMatch(text)) {
      return Text(text, style: baseStyle);
    }
    final spans = <TextSpan>[];
    int lastEnd = 0;
    for (final match in pattern.allMatches(text)) {
      if (match.start > lastEnd) {
        spans.add(TextSpan(text: text.substring(lastEnd, match.start)));
      }
      spans.add(TextSpan(text: match.group(1), style: boldStyle));
      lastEnd = match.end;
    }
    if (lastEnd < text.length) {
      spans.add(TextSpan(text: text.substring(lastEnd)));
    }
    return Text.rich(TextSpan(style: baseStyle, children: spans));
  }

  Widget _buildMessageBubble(
    _ChatMessage msg,
    bool isDark, {
    required bool showBottomDivider,
  }) {
    final isUser = msg.sender == 'user';
    final screenWidth = MediaQuery.sizeOf(context).width;

    final Widget bubble;
    if (isUser) {
      bubble = Align(
        alignment: Alignment.centerRight,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: screenWidth * 0.78),
          child: Container(
            margin: const EdgeInsets.fromLTRB(0, 6, 4, 20),
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 10),
            decoration: BoxDecoration(
              color: isDark
                  ? const Color(0xFF23252F)
                  : const Color(0xFF18241D),
              borderRadius: BorderRadius.circular(18),
            ),
            child: Text(
              msg.text,
              style: TextStyle(
                color: isDark ? const Color(0xFFF4F5F8) : Colors.white,
                fontSize: 15,
                height: 1.45,
              ),
            ),
          ),
        ),
      );
    } else {
      bubble = Padding(
        padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (msg.isUrgent)
              Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: isDark
                      ? const Color(0xFF2D191C)
                      : const Color(0xFFFDECEC),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: isDark
                        ? const Color(0xFF5A2A31)
                        : const Color(0xFFF6C8C8),
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.warning_amber_rounded,
                      color: isDark
                          ? const Color(0xFFF87171)
                          : const Color(0xFFB91C1C),
                      size: 18,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Urgent Care Notice: These symptoms may require immediate emergency medical attention. Please seek urgent in-person care or contact emergency services now.',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: isDark
                              ? const Color(0xFFFECACA)
                              : const Color(0xFF7A2828),
                          height: 1.35,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 6,
                  height: 6,
                  decoration: const BoxDecoration(
                    color: Color(0xFF2EB872),
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 7),
                Text(
                  'CARESENSE',
                  style: TextStyle(
                    color: isDark
                        ? const Color(0xFF8C8F9E)
                        : const Color(0xFF6E717C),
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.9,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            _buildEditorialBodyText(msg.text, isDark),
            if (msg.sources.isNotEmpty) ...[
              const SizedBox(height: 12),
              _buildCollapsibleSources(msg, isDark),
            ],
            SizedBox(height: showBottomDivider ? 20 : 12),
            if (showBottomDivider)
              Divider(
                height: 1,
                thickness: 1,
                color: isDark
                    ? const Color(0xFF1E2028)
                    : Colors.black.withValues(alpha: 0.08),
              ),
            if (showBottomDivider) const SizedBox(height: 16),
          ],
        ),
      );
    }

    return _MessageEntrance(
      key: ValueKey('msg-${msg.id}'),
      child: bubble,
    );
  }

  Widget _buildCollapsibleSources(_ChatMessage msg, bool isDark) {
    final bool isExpanded = _expandedSourceMessageIds.contains(msg.id);
    final int count = msg.sources.length;
    final String label = count == 1 ? '1 source' : '$count sources';
    final Color mutedColor =
        isDark ? const Color(0xFF8E91A0) : const Color(0xFF6A6D76);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            HapticFeedback.selectionClick();
            setState(() {
              if (isExpanded) {
                _expandedSourceMessageIds.remove(msg.id);
              } else {
                _expandedSourceMessageIds.add(msg.id);
              }
            });
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    color: mutedColor,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(width: 2),
                AnimatedRotation(
                  turns: isExpanded ? 0.5 : 0.0,
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOutCubic,
                  child: Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 16,
                    color: mutedColor,
                  ),
                ),
              ],
            ),
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topLeft,
          child: isExpanded
              ? Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    physics: const BouncingScrollPhysics(),
                    child: Row(
                      children: [
                        for (int i = 0; i < msg.sources.length; i++) ...[
                          Container(
                            height: 36,
                            padding: const EdgeInsets.symmetric(horizontal: 11),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? const Color(0xFF1A1C23)
                                  : Colors.white,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: isDark
                                    ? const Color(0xFF2A2C38)
                                    : const Color(0xFFE4E2D8),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  '${i + 1}',
                                  style: TextStyle(
                                    color: mutedColor,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(width: 7),
                                Text(
                                  msg.sources[i]['title'] ?? '',
                                  maxLines: 1,
                                  softWrap: false,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: isDark
                                        ? const Color(0xFFD4D6E0)
                                        : const Color(0xFF1C201E),
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (i < msg.sources.length - 1)
                            const SizedBox(width: 8),
                        ],
                      ],
                    ),
                  ),
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }

  Widget _buildInputComposer(bool isDark) {
    final bool canSend = _hasText && !_isLoading;
    final bool medsActive = _includeMeds && _activeMeds.isNotEmpty;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
      child: AnimatedContainer(
        key: widget.chatInputKey,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF1A1B22) : Colors.white,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(
            color: isDark
                ? (_isFocused
                    ? const Color(0xFF3E4254)
                    : const Color(0xFF2A2C36))
                : (_isFocused
                    ? const Color(0xFFB5BCA0)
                    : HomePalette.sageWellness.border),
            width: 1.0,
          ),
          boxShadow: [
            BoxShadow(
              color: isDark
                  ? const Color(0x28000000)
                  : const Color(0x0D18241D),
              blurRadius: isDark ? 14 : 10,
              offset: Offset(0, isDark ? 4 : 3),
            ),
          ],
        ),
        child: AnimatedSize(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          alignment: Alignment.bottomCenter,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                child: TextField(
                  controller: _controller,
                  focusNode: _inputFocusNode,
                  minLines: 1,
                  maxLines: 5,
                  textInputAction: TextInputAction.send,
                  cursorColor: isDark
                      ? const Color(0xFF2EB872)
                      : const Color(0xFF18241D),
                  style: TextStyle(
                    color: isDark ? Colors.white : const Color(0xFF14161B),
                    fontSize: 15,
                    height: 1.4,
                  ),
                  decoration: InputDecoration(
                    hintText: 'Ask CareSense',
                    hintStyle: TextStyle(
                      color: isDark
                          ? const Color(0xFF7E8190)
                          : const Color(0xFF8A8D96),
                      fontSize: 15,
                    ),
                    filled: false,
                    fillColor: Colors.transparent,
                    isCollapsed: false,
                    isDense: true,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    disabledBorder: InputBorder.none,
                    contentPadding: EdgeInsets.zero,
                  ),
                  onSubmitted: (_) => _sendMessage(),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 0, 8, 8),
                child: Row(
                  children: [
                    _SpringyChatTap(
                      pressedScale: 0.95,
                      onTap: _toggleMedsContext,
                      child: AnimatedContainer(
                        key: widget.myMedsToggleKey,
                        duration: const Duration(milliseconds: 180),
                        curve: Curves.easeOutCubic,
                        height: 30,
                        padding: const EdgeInsets.symmetric(horizontal: 11),
                        decoration: BoxDecoration(
                          color: isDark
                              ? (medsActive
                                  ? const Color(0xFF163023)
                                  : const Color(0xFF23252F))
                              : (medsActive
                                  ? HomePalette.sageWellness.accentSoft
                                  : const Color(0xFFF1F3EA)),
                          borderRadius: BorderRadius.circular(99),
                          border: isDark && medsActive
                              ? Border.all(color: const Color(0xFF24543B))
                              : null,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: isDark
                                    ? (medsActive
                                        ? const Color(0xFF4ADE80)
                                        : const Color(0xFF6E7180))
                                    : (medsActive
                                        ? HomePalette.sageWellness.success
                                        : HomePalette.sageWellness.inkMuted),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              'My meds',
                              style: TextStyle(
                                color: isDark
                                    ? (medsActive
                                        ? const Color(0xFF4ADE80)
                                        : const Color(0xFF8E91A0))
                                    : (medsActive
                                        ? HomePalette.sageWellness.success
                                        : HomePalette
                                            .sageWellness.inkSecondary),
                                fontSize: 12.5,
                                fontWeight: medsActive
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const Spacer(),
                    _SpringyChatTap(
                      pressedScale: 0.92,
                      mediumHaptic: true,
                      onTap: canSend ? _sendMessage : null,
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        curve: Curves.easeOutCubic,
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          color: isDark
                              ? (canSend
                                  ? const Color(0xFFF2F3F7)
                                  : const Color(0xFF242630))
                              : (canSend
                                  ? const Color(0xFF18241D)
                                  : const Color(0xFFECEAE2)),
                          shape: BoxShape.circle,
                        ),
                        child: Center(
                          child: _isLoading
                              ? SizedBox(
                                  width: 15,
                                  height: 15,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: isDark
                                        ? const Color(0xFF2EB872)
                                        : const Color(0xFF18241D),
                                  ),
                                )
                              : Icon(
                                  Icons.arrow_upward_rounded,
                                  size: 18,
                                  color: isDark
                                      ? (canSend
                                          ? const Color(0xFF121215)
                                          : const Color(0xFF5A5D6C))
                                      : (canSend
                                          ? Colors.white
                                          : const Color(0xFF9A9CA6)),
                                ),
                        ),
                      ),
                    ),
                  ],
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
    super.build(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final canvasColor =
        isDark ? const Color(0xFF121215) : HomePalette.sageWellness.canvas;
    final totalItemCount = _messages.length + (_isLoading ? 1 : 0);

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
        statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
      ),
      child: Scaffold(
        backgroundColor: canvasColor,
        body: Column(
          children: [
            _buildHeader(context, isDark),
            Expanded(
              child: NotificationListener<ScrollNotification>(
                onNotification: _handleChatScrollNotification,
                child: ListView.builder(
                  controller: _scrollController,
                  physics: const BouncingScrollPhysics(
                    parent: AlwaysScrollableScrollPhysics(),
                  ),
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
                  itemCount: totalItemCount,
                  itemBuilder: (context, index) {
                    if (index >= _messages.length) {
                      return const _TypingIndicatorBubble();
                    }
                    final msg = _messages[index];
                    final bool showBottomDivider =
                        msg.sender != 'user' && index < totalItemCount - 1;
                    return _buildMessageBubble(
                      msg,
                      isDark,
                      showBottomDivider: showBottomDivider,
                    );
                  },
                ),
              ),
            ),
            Container(
              padding: const EdgeInsets.only(top: 8),
              decoration: BoxDecoration(
                color: canvasColor,
                border: Border(
                  top: BorderSide(
                    color: isDark
                        ? const Color(0xFF1E2028)
                        : Colors.black.withValues(alpha: 0.08),
                    width: 0.8,
                  ),
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _buildFollowUpChips(isDark),
                  if (_screeningContext != null &&
                      _screeningContext!.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: InputChip(
                          avatar: Icon(
                            Icons.document_scanner_outlined,
                            size: 16,
                            color: isDark
                                ? const Color(0xFF2EB872)
                                : const Color(0xFF1F6E43),
                          ),
                          label: Text(
                            _formatScreeningChipLabel(_screeningContext!),
                            style: TextStyle(
                              color: isDark
                                  ? const Color(0xFFE4E6EE)
                                  : const Color(0xFF1C201E),
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          backgroundColor: isDark
                              ? const Color(0xFF1A1C23)
                              : Colors.white,
                          deleteIconColor: isDark
                              ? const Color(0xFF9A9CA8)
                              : const Color(0xFF6A6D76),
                          side: BorderSide(
                            color: isDark
                                ? const Color(0xFF2A2C38)
                                : const Color(0xFFE2E0D6),
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(99),
                          ),
                          onDeleted: () =>
                              setState(() => _screeningContext = null),
                        ),
                      ),
                    ),
                  _buildInputComposer(isDark),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: Text(
                      'Informational only — not a medical diagnosis.',
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: isDark
                            ? const Color(0xFF646776)
                            : const Color(0xFF8A8D96),
                        fontSize: 11,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SpringyChatTap extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final double pressedScale;
  final bool mediumHaptic;

  const _SpringyChatTap({
    required this.child,
    required this.onTap,
    this.pressedScale = 0.95,
    this.mediumHaptic = false,
  });

  @override
  State<_SpringyChatTap> createState() => _SpringyChatTapState();
}

class _SpringyChatTapState extends State<_SpringyChatTap> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: enabled ? (_) => setState(() => _pressed = true) : null,
      onTapUp: enabled ? (_) => setState(() => _pressed = false) : null,
      onTapCancel: () {
        if (_pressed) setState(() => _pressed = false);
      },
      onTap: enabled
          ? () {
              if (widget.mediumHaptic) {
                HapticFeedback.mediumImpact();
              } else {
                HapticFeedback.selectionClick();
              }
              widget.onTap!();
            }
          : null,
      child: AnimatedScale(
        scale: _pressed ? widget.pressedScale : 1.0,
        duration: Duration(milliseconds: _pressed ? 90 : 260),
        curve: _pressed ? Curves.easeOutCubic : Curves.easeOutBack,
        child: widget.child,
      ),
    );
  }
}

class _MessageEntrance extends StatelessWidget {
  final Widget child;

  const _MessageEntrance({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0.0, end: 1.0),
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeOutCubic,
      builder: (context, value, child) {
        final opacity = value.clamp(0.0, 1.0);
        return Opacity(
          opacity: opacity,
          child: Transform.translate(
            offset: Offset(0, 12 * (1.0 - value)),
            child: child,
          ),
        );
      },
      child: child,
    );
  }
}

class _TypingIndicatorBubble extends StatefulWidget {
  const _TypingIndicatorBubble();

  @override
  State<_TypingIndicatorBubble> createState() => _TypingIndicatorBubbleState();
}

class _TypingIndicatorBubbleState extends State<_TypingIndicatorBubble>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 950),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 8, 4, 16),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedBuilder(
              animation: _controller,
              builder: (context, _) {
                return Row(
                  mainAxisSize: MainAxisSize.min,
                  children: List.generate(3, (index) {
                    final phase = (_controller.value - index * 0.18) % 1.0;
                    final wave = (phase < 0.5 ? phase * 2 : (1.0 - phase) * 2)
                        .clamp(0.0, 1.0);
                    return Container(
                      margin: EdgeInsets.only(right: index < 2 ? 4 : 0),
                      child: Transform.translate(
                        offset: Offset(0, -3.5 * wave),
                        child: Opacity(
                          opacity: 0.35 + (0.65 * wave),
                          child: Container(
                            width: 6,
                            height: 6,
                            decoration: const BoxDecoration(
                              color: Color(0xFF2EB872),
                              shape: BoxShape.circle,
                            ),
                          ),
                        ),
                      ),
                    );
                  }),
                );
              },
            ),
            const SizedBox(width: 9),
            Text(
              'Thinking...',
              style: TextStyle(
                color: isDark
                    ? const Color(0xFF8C8F9E)
                    : const Color(0xFF6E717C),
                fontSize: 13,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
