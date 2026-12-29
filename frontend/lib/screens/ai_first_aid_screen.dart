import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:frontend/core/api_constants.dart';
import 'package:frontend/widgets/care_sense_toast.dart';
import 'package:frontend/core/home_palette.dart';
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

  const AIFirstAidScreen({
    super.key,
    this.initialPrompt,
    this.initialCategory,
    this.screeningContext,
    this.attachMedsByDefault = false,
    this.requestToken = 0,
    this.refreshToken = 0,
    this.httpClient,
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
  static const HomePalette _p = HomePalette.active;
  static const Color _sageTint = Color(0xFFECEFD9);
  static const Color _forestSage = Color(0xFF4D6B4B);
  static const Color _deepCharcoal = Color(0xFF1F2B21);
  static const Color _oliveSlate = Color(0xFF58695A);
  static const Color _mutedSage = Color(0xFF7D8E7E);
  static const Color _disabledIcon = Color(0xFF9EB09F);
  static const Color _border = Color(0xFFD4DAC2);
  static const Color _surface = Color(0xFFFAFBF7);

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
    _lastHandledRequestToken = widget.requestToken;

    _controller.addListener(_onTextChanged);
    _inputFocusNode.addListener(_onFocusChanged);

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
      });

      final String? prompt = widget.initialPrompt?.trim();
      _loadActiveMedications().then((_) {
        if (mounted && prompt != null && prompt.isNotEmpty) {
          _sendMessage(overrideText: prompt);
        }
      });
    }
  }

  @override
  void dispose() {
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
    setState(() => _includeMeds = nextSelected);
  }

  Future<List<Map<String, dynamic>>> _loadActiveMedications() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      try {
        await prefs.reload();
      } catch (_) {}
      final String medsJson = prefs.getString('saved_medications') ?? '[]';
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
          ? await client.post(uri, headers: headers, body: body)
          : await http.post(uri, headers: headers, body: body);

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

  Widget _buildHeader(BuildContext context) {
    final topInset = MediaQuery.paddingOf(context).top;
    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(20, topInset + 12, 20, 14),
      decoration: BoxDecoration(
        color: _surface,
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(28)),
        border: const Border(
          bottom: BorderSide(color: _border, width: 1),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 14,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: const [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'CareSense AI',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: _deepCharcoal,
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.4,
                  ),
                ),
                SizedBox(height: 1),
                Text(
                  'Dermatology & medication support',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: _oliveSlate,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFilterBar() {
    final bool medsActive = _includeMeds && _activeMeds.isNotEmpty;
    final String medsLabel = medsActive ? 'My meds: On' : 'My meds: Off';

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      physics: const BouncingScrollPhysics(
        parent: AlwaysScrollableScrollPhysics(),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          _CategoryPill(
            label: 'All',
            selected: _selectedCategory == null,
            onTap: () => setState(() => _selectedCategory = null),
          ),
          const SizedBox(width: 8),
          _CategoryPill(
            label: 'Dermatology',
            selected: _selectedCategory == 'dermatology',
            onTap: () => setState(() => _selectedCategory = 'dermatology'),
          ),
          const SizedBox(width: 8),
          _CategoryPill(
            label: 'Medications',
            selected: _selectedCategory == 'medication',
            onTap: () => setState(() => _selectedCategory = 'medication'),
          ),
          const SizedBox(width: 8),
          _SpringyChatTap(
            pressedScale: 0.95,
            onTap: _toggleMedsContext,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOutCubic,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: medsActive ? _forestSage : _surface,
                borderRadius: BorderRadius.circular(99),
                border: Border.all(
                  color: medsActive ? _forestSage : _border,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.medication_outlined,
                    size: 15,
                    color: medsActive ? _surface : _oliveSlate,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    medsLabel,
                    style: TextStyle(
                      color: medsActive ? _surface : _oliveSlate,
                      fontSize: 12.5,
                      fontWeight:
                          medsActive ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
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

  Widget _buildFollowUpChips() {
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

    final bool visible = _showSuggestionsBar && chips.isNotEmpty;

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
                      height: 38,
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
                                horizontal: 14,
                              ),
                              decoration: BoxDecoration(
                                color: _surface,
                                borderRadius: BorderRadius.circular(99),
                                border: Border.all(color: _border),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    prompt,
                                    maxLines: 1,
                                    softWrap: false,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: _deepCharcoal,
                                      fontSize: 13,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  const Icon(
                                    Icons.north_east_rounded,
                                    size: 14,
                                    color: _forestSage,
                                  ),
                                ],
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

  Widget _buildMessageBubble(_ChatMessage msg) {
    final isUser = msg.sender == 'user';
    final screenWidth = MediaQuery.sizeOf(context).width;
    final maxBubbleWidth = screenWidth * (isUser ? 0.80 : 0.88);

    final Widget bubble;
    if (isUser) {
      bubble = Align(
        alignment: Alignment.centerRight,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxBubbleWidth),
          child: Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 12),
            decoration: BoxDecoration(
              color: _deepCharcoal,
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(20),
                topRight: Radius.circular(20),
                bottomLeft: Radius.circular(20),
                bottomRight: Radius.circular(6),
              ),
              boxShadow: [
                BoxShadow(
                  color: _deepCharcoal.withValues(alpha: 0.14),
                  blurRadius: 10,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Text(
              msg.text,
              style: const TextStyle(
                color: _surface,
                fontSize: 14.5,
                height: 1.45,
              ),
            ),
          ),
        ),
      );
    } else {
      bubble = Align(
        alignment: Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxBubbleWidth),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (msg.isUrgent)
                Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF9EAEA),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: const Color(0xFFB84A4A).withValues(alpha: 0.55),
                    ),
                  ),
                  child: const Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.warning_amber_rounded,
                        color: Color(0xFFB84A4A),
                        size: 18,
                      ),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Urgent Care Notice: These symptoms may require immediate emergency medical attention. Please seek urgent in-person care or contact emergency services now.',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF7A2828),
                            height: 1.35,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: _surface,
                  borderRadius: const BorderRadius.only(
                    topLeft: Radius.circular(20),
                    topRight: Radius.circular(20),
                    bottomRight: Radius.circular(20),
                    bottomLeft: Radius.circular(6),
                  ),
                  border: Border.all(color: _border),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.04),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 20,
                          height: 20,
                          decoration: const BoxDecoration(
                            color: _sageTint,
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.auto_awesome_rounded,
                            size: 12,
                            color: _forestSage,
                          ),
                        ),
                        const SizedBox(width: 7),
                        const Text(
                          'CareSense AI',
                          style: TextStyle(
                            color: _oliveSlate,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      msg.text,
                      style: const TextStyle(
                        color: _deepCharcoal,
                        fontSize: 14.5,
                        height: 1.5,
                      ),
                    ),
                    if (msg.sources.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      _buildCollapsibleSources(msg),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    return _MessageEntrance(
      key: ValueKey('msg-${msg.id}'),
      child: bubble,
    );
  }

  Widget _buildCollapsibleSources(_ChatMessage msg) {
    final bool isExpanded = _expandedSourceMessageIds.contains(msg.id);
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
                const Icon(
                  Icons.menu_book_rounded,
                  size: 13,
                  color: _mutedSage,
                ),
                const SizedBox(width: 5),
                Text(
                  'Sources (${msg.sources.length})',
                  style: const TextStyle(
                    color: _oliveSlate,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 2),
                AnimatedRotation(
                  turns: isExpanded ? 0.5 : 0.0,
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOutCubic,
                  child: const Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 16,
                    color: _mutedSage,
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
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: msg.sources.map((src) {
                      return Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: _sageTint,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.menu_book_rounded,
                              size: 13,
                              color: _forestSage,
                            ),
                            const SizedBox(width: 5),
                            Flexible(
                              child: Text(
                                src['title'] ?? '',
                                style: const TextStyle(
                                  color: _deepCharcoal,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    }).toList(),
                  ),
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }

  Widget _buildInputComposer() {
    final bool canSend = _hasText && !_isLoading;
    final bool medsActive = _includeMeds && _activeMeds.isNotEmpty;
    final String contextLabel = medsActive ? 'My meds: On' : 'My meds: Off';

    return AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      margin: const EdgeInsets.fromLTRB(14, 4, 14, 10),
      decoration: BoxDecoration(
        color: _surface,
        borderRadius: BorderRadius.circular(28),
        border: Border.all(
          color: _isFocused ? _forestSage : _border,
          width: _isFocused ? 1.5 : 1.0,
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x141F2B21),
            blurRadius: 16,
            offset: Offset(0, 4),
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
              padding: const EdgeInsets.fromLTRB(20, 12, 16, 6),
              child: TextField(
                controller: _controller,
                focusNode: _inputFocusNode,
                minLines: 1,
                maxLines: 5,
                textInputAction: TextInputAction.send,
                style: const TextStyle(
                  color: _deepCharcoal,
                  fontSize: 15,
                  height: 1.4,
                ),
                decoration: const InputDecoration(
                  hintText: 'Ask CareSense',
                  hintStyle: TextStyle(
                    color: _mutedSage,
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
              padding: const EdgeInsets.fromLTRB(14, 2, 10, 8),
              child: Row(
                children: [
                  _SpringyChatTap(
                    pressedScale: 0.95,
                    onTap: _toggleMedsContext,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      curve: Curves.easeOutCubic,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: medsActive
                            ? _sageTint
                            : const Color(0xFFF4F5EA),
                        borderRadius: BorderRadius.circular(99),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.medication_outlined,
                            size: 14,
                            color: medsActive ? _forestSage : _mutedSage,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            contextLabel,
                            style: TextStyle(
                              color: medsActive ? _deepCharcoal : _mutedSage,
                              fontSize: 12,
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
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: canSend ? _deepCharcoal : _sageTint,
                        shape: BoxShape.circle,
                      ),
                      child: Center(
                        child: _isLoading
                            ? const SizedBox(
                                width: 17,
                                height: 17,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: _forestSage,
                                ),
                              )
                            : Icon(
                                Icons.arrow_upward_rounded,
                                size: 20,
                                color: canSend ? _surface : _disabledIcon,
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
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final totalItemCount = _messages.length + (_isLoading ? 1 : 0);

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
            _buildFilterBar(),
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
                    return _buildMessageBubble(_messages[index]);
                  },
                ),
              ),
            ),
            Container(
              padding: const EdgeInsets.only(top: 10),
              decoration: BoxDecoration(
                color: _p.canvas,
                border: Border(
                  top: BorderSide(
                    color: _border.withValues(alpha: 0.45),
                    width: 0.8,
                  ),
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _buildFollowUpChips(),
                  if (_screeningContext != null &&
                      _screeningContext!.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 2,
                      ),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: InputChip(
                          avatar: const Icon(
                            Icons.document_scanner_outlined,
                            size: 16,
                            color: _forestSage,
                          ),
                          label: Text(
                            _formatScreeningChipLabel(_screeningContext!),
                            style: const TextStyle(
                              color: _deepCharcoal,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          backgroundColor: _surface,
                          deleteIconColor: _oliveSlate,
                          side: const BorderSide(color: _border),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(99),
                          ),
                          onDeleted: () =>
                              setState(() => _screeningContext = null),
                        ),
                      ),
                    ),
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.info_outline_rounded,
                          size: 13,
                          color: _mutedSage,
                        ),
                        SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            'Informational only — not a medical diagnosis. Consult a doctor.',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: _oliveSlate,
                              fontSize: 11.5,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  _buildInputComposer(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CategoryPill extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _CategoryPill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return _SpringyChatTap(
      pressedScale: 0.95,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? const Color(0xFF1F2B21) : const Color(0xFFFAFBF7),
          borderRadius: BorderRadius.circular(99),
          border: Border.all(
            color: selected
                ? const Color(0xFF1F2B21)
                : const Color(0xFFD4DAC2),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (selected) ...[
              const Icon(
                Icons.check_rounded,
                size: 14,
                color: Color(0xFFFAFBF7),
              ),
              const SizedBox(width: 5),
            ],
            Text(
              label,
              style: TextStyle(
                color: selected
                    ? const Color(0xFFFAFBF7)
                    : const Color(0xFF1F2B21),
                fontSize: 13,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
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
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        decoration: BoxDecoration(
          color: const Color(0xFFFAFBF7),
          borderRadius: const BorderRadius.only(
            topLeft: Radius.circular(20),
            topRight: Radius.circular(20),
            bottomRight: Radius.circular(20),
            bottomLeft: Radius.circular(6),
          ),
          border: Border.all(color: const Color(0xFFD4DAC2)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.04),
              blurRadius: 12,
              offset: const Offset(0, 4),
            ),
          ],
        ),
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
                          opacity: 0.4 + (0.6 * wave),
                          child: Container(
                            width: 6,
                            height: 6,
                            decoration: const BoxDecoration(
                              color: Color(0xFF4D6B4B),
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
            const Text(
              'Thinking...',
              style: TextStyle(
                color: Color(0xFF58695A),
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
