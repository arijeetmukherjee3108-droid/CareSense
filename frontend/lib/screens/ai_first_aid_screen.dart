import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:frontend/core/api_constants.dart';
import 'package:frontend/services/notification_service.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class _ChatMessage {
  final String sender;
  final String text;
  final List<Map<String, String>> sources;
  final List<String> followUps;
  final bool isUrgent;

  const _ChatMessage({
    required this.sender,
    required this.text,
    this.sources = const [],
    this.followUps = const [],
    this.isUrgent = false,
  });
}

class AIFirstAidScreen extends StatefulWidget {
  final String? initialPrompt;
  final String? initialCategory;
  final Map<String, dynamic>? screeningContext;
  final bool attachMedsByDefault;
  final int requestToken;
  final int refreshToken;

  const AIFirstAidScreen({
    super.key,
    this.initialPrompt,
    this.initialCategory,
    this.screeningContext,
    this.attachMedsByDefault = false,
    this.requestToken = 0,
    this.refreshToken = 0,
  });

  @override
  State<AIFirstAidScreen> createState() => _AIFirstAidScreenState();
}

class _AIFirstAidScreenState extends State<AIFirstAidScreen> {
  static const List<String> _starterPrompts = [
    'What are the ABCDE signs of melanoma?',
    'What does 1-0-1 after meals mean?',
    'How should I interpret a Grad-CAM heatmap?',
  ];

  final TextEditingController _controller = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final List<_ChatMessage> _messages = [];

  bool _isLoading = false;
  bool _includeMeds = false;
  bool _medsLoaded = false;
  String? _selectedCategory; // null = All, 'dermatology', 'medication'
  Map<String, dynamic>? _screeningContext;
  List<Map<String, dynamic>> _activeMeds = [];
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
    _controller.dispose();
    _scrollController.dispose();
    super.dispose();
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
        sender: 'ai',
        text:
            'Hello $firstName!\n\nI am your CareSense AI Assistant for dermatology screening education '
            'and prescription/medication support. I answer using CareSense\'s curated knowledge base '
            'and any context you choose to share.\n\nHow can I help you today?',
      ),
    );
  }

  Future<List<Map<String, dynamic>>> _loadActiveMedications() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final String medsJson = prefs.getString('saved_medications') ?? '[]';
      final dynamic decoded = jsonDecode(medsJson);
      if (decoded is! List) {
        if (mounted) {
          setState(() {
            _activeMeds = [];
            _medsLoaded = true;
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
            : NotificationService.parseNullableDurationDays(med['duration_days']);

        final String? startStr = med['start_date']?.toString();
        if (duration != null && duration > 0 && startStr != null && startStr.isNotEmpty) {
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
          _medsLoaded = true;
        });
      }
      return active;
    } catch (_) {
      if (mounted) {
        setState(() {
          _activeMeds = [];
          _medsLoaded = true;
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
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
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
      final pct = rawConf <= 1.0 ? (rawConf * 100).round() : rawConf.round();
      return 'Context: $classLabel ($pct%)';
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

  List<Map<String, String>> _buildHistoryPayload() {
    // Exclude the static welcome message at index 0 and cap to last 6 turns.
    if (_messages.length <= 1) return const [];
    final conversation = _messages.sublist(1);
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

    // Build history before appending the new user message.
    final historyPayload = _buildHistoryPayload();

    setState(() {
      _messages.add(_ChatMessage(sender: 'user', text: text));
      _isLoading = true;
    });
    if (overrideText == null) {
      _controller.clear();
    }
    _scrollToBottom();

    List<Map<String, dynamic>>? medsPayload;
    if (_includeMeds) {
      final active = await _loadActiveMedications();
      if (active.isNotEmpty) {
        medsPayload = active;
      }
    }

    final Map<String, dynamic> payload = {
      'message': text,
    };
    if (historyPayload.isNotEmpty) {
      payload['history'] = historyPayload;
    }
    if (_selectedCategory != null) {
      payload['category'] = _selectedCategory;
    }
    if (_screeningContext != null && _screeningContext!.isNotEmpty) {
      payload['screening_context'] = _screeningContext;
    }
    if (medsPayload != null && medsPayload.isNotEmpty) {
      payload['medications_context'] = medsPayload;
    }

    try {
      final response = await http.post(
        Uri.parse(ApiConstants.chatEndpoint),
        headers: {
          'Content-Type': 'application/json',
          'X-Pinggy-No-Screen': 'true',
          'User-Agent': 'CareSenseApp/1.0',
        },
        body: jsonEncode(payload),
      );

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
          _messages.add(
            _ChatMessage(
              sender: 'ai',
              text: replyText,
              sources: sources,
              followUps: followUps,
              isUrgent: isUrgent,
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
          _messages.add(_ChatMessage(sender: 'ai', text: errMsg));
        });
      }
    } catch (_) {
      setState(() {
        _messages.add(
          const _ChatMessage(
            sender: 'ai',
            text: 'Network error. Please check your connection and backend URL.',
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

  Widget _buildFilterBar(ThemeData theme, bool isDark) {
    final String medsLabel = !_medsLoaded
        ? 'Include My Meds'
        : _activeMeds.isEmpty
            ? 'No saved meds'
            : _includeMeds
                ? 'Using ${_activeMeds.length} saved med${_activeMeds.length == 1 ? '' : 's'}'
                : 'Include My Meds (${_activeMeds.length})';

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          ChoiceChip(
            label: const Text('All'),
            selected: _selectedCategory == null,
            selectedColor: theme.primaryColor.withValues(alpha: 0.22),
            onSelected: (_) => setState(() => _selectedCategory = null),
          ),
          const SizedBox(width: 8),
          ChoiceChip(
            label: const Text('Dermatology'),
            selected: _selectedCategory == 'dermatology',
            selectedColor: theme.primaryColor.withValues(alpha: 0.22),
            onSelected: (_) =>
                setState(() => _selectedCategory = 'dermatology'),
          ),
          const SizedBox(width: 8),
          ChoiceChip(
            label: const Text('Medications'),
            selected: _selectedCategory == 'medication',
            selectedColor: theme.primaryColor.withValues(alpha: 0.22),
            onSelected: (_) => setState(() => _selectedCategory = 'medication'),
          ),
          const SizedBox(width: 8),
          FilterChip(
            avatar: Icon(
              Icons.medication_rounded,
              size: 16,
              color: _includeMeds && _activeMeds.isNotEmpty
                  ? theme.primaryColor
                  : (isDark ? Colors.grey[400] : Colors.grey[600]),
            ),
            label: Text(medsLabel),
            selected: _includeMeds && _activeMeds.isNotEmpty,
            selectedColor: theme.primaryColor.withValues(alpha: 0.22),
            onSelected: (selected) async {
              final active = await _loadActiveMedications();
              if (!mounted) return;
              if (selected && active.isEmpty) {
                setState(() => _includeMeds = false);
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text(
                      'No active saved medications found. Add medications in the Meds tab first.',
                    ),
                  ),
                );
                return;
              }
              setState(() => _includeMeds = selected);
            },
          ),
        ],
      ),
    );
  }

  Widget _buildStarterChips(ThemeData theme, bool isDark) {
    if (_isLoading) return const SizedBox.shrink();

    final hasUserMessage = _messages.any((m) => m.sender == 'user');
    List<String> chips;
    if (!hasUserMessage) {
      chips = _starterPrompts;
    } else if (_messages.isNotEmpty && _messages.last.sender == 'ai') {
      chips = _messages.last.followUps;
    } else {
      chips = const [];
    }

    if (chips.isEmpty) return const SizedBox.shrink();

    return SizedBox(
      height: 44,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        itemCount: chips.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final prompt = chips[index];
          return ActionChip(
            label: Text(
              prompt,
              style: TextStyle(
                fontSize: 12,
                color: isDark ? Colors.white : Colors.black87,
              ),
            ),
            backgroundColor:
                isDark ? const Color(0xFF1E2B3D) : Colors.grey[100],
            side: BorderSide(color: theme.primaryColor.withValues(alpha: 0.35)),
            onPressed: () => _sendMessage(overrideText: prompt),
          );
        },
      ),
    );
  }

  Widget _buildMessageBubble(_ChatMessage msg, ThemeData theme, bool isDark) {
    final isUser = msg.sender == 'user';
    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.85,
        ),
        child: Column(
          crossAxisAlignment:
              isUser ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          children: [
            if (!isUser && msg.isUrgent)
              Container(
                margin: const EdgeInsets.only(bottom: 6),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: isDark ? const Color(0xFF3B1515) : Colors.red[50],
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: Colors.redAccent.withValues(alpha: 0.8),
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(
                      Icons.warning_amber_rounded,
                      color: Colors.redAccent,
                      size: 18,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Urgent Care Notice: These symptoms may require immediate emergency medical attention. Please seek urgent in-person care or contact emergency services now.',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: isDark ? Colors.red[100] : Colors.red[900],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            Container(
              margin: EdgeInsets.only(
                bottom: (!isUser && msg.sources.isNotEmpty) ? 6 : 12,
              ),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: isUser
                    ? theme.primaryColor
                    : (isDark ? const Color(0xFF1E2B3D) : Colors.grey[200]),
                borderRadius: BorderRadius.circular(16).copyWith(
                  bottomRight: isUser
                      ? const Radius.circular(0)
                      : const Radius.circular(16),
                  bottomLeft: !isUser
                      ? const Radius.circular(0)
                      : const Radius.circular(16),
                ),
              ),
              child: Text(
                msg.text,
                style: TextStyle(
                  color: isUser
                      ? Colors.white
                      : (isDark ? Colors.white : Colors.black87),
                  fontSize: 15,
                  height: 1.4,
                ),
              ),
            ),
            if (!isUser && msg.sources.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: msg.sources.map((src) {
                    return Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: theme.primaryColor.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: theme.primaryColor.withValues(alpha: 0.3),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.menu_book_rounded,
                            size: 12,
                            color: theme.primaryColor,
                          ),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              src['title'] ?? '',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w500,
                                color: isDark
                                    ? Colors.teal[200]
                                    : theme.primaryColor,
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  }).toList(),
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'CareSense AI Assistant',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            Text(
              'Dermatology & Medication Support',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.normal,
                color: isDark ? Colors.grey[400] : Colors.grey[600],
              ),
            ),
          ],
        ),
      ),
      body: Column(
        children: [
          _buildFilterBar(theme, isDark),
          Expanded(
            child: ListView.builder(
              controller: _scrollController,
              padding: const EdgeInsets.all(16.0),
              itemCount: _messages.length,
              itemBuilder: (context, index) =>
                  _buildMessageBubble(_messages[index], theme, isDark),
            ),
          ),
          _buildStarterChips(theme, isDark),
          if (_isLoading)
            const Padding(
              padding: EdgeInsets.all(8.0),
              child: CircularProgressIndicator(),
            ),
          if (_screeningContext != null && _screeningContext!.isNotEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: InputChip(
                  avatar: Icon(
                    Icons.document_scanner_outlined,
                    size: 16,
                    color: theme.primaryColor,
                  ),
                  label: Text(_formatScreeningChipLabel(_screeningContext!)),
                  onDeleted: () => setState(() => _screeningContext = null),
                ),
              ),
            ),
          // Non-diagnostic disclaimer banner
          Container(
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
            color: isDark ? const Color(0xFF2A1C16) : Colors.amber[50],
            child: Row(
              children: [
                Icon(
                  Icons.info_outline_rounded,
                  size: 16,
                  color: Colors.orange[400],
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'For informational and screening support only—not a medical diagnosis. Consult a qualified doctor.',
                    style: TextStyle(
                      fontSize: 12,
                      color: isDark ? Colors.orange[300] : Colors.orange[900],
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: isDark ? const Color(0xFF18201F) : Colors.white,
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.05),
                  blurRadius: 10,
                  offset: const Offset(0, -5),
                ),
              ],
            ),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _controller,
                    decoration: InputDecoration(
                      hintText:
                          'Ask about skin lesions, Grad-CAM, or prescriptions...',
                      filled: true,
                      fillColor:
                          isDark ? const Color(0xFF1E2B3D) : Colors.grey[100],
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(24),
                        borderSide: BorderSide.none,
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 12,
                      ),
                    ),
                    onSubmitted: (_) => _sendMessage(),
                  ),
                ),
                const SizedBox(width: 8),
                CircleAvatar(
                  backgroundColor: theme.primaryColor,
                  child: IconButton(
                    icon: const Icon(Icons.send, color: Colors.white),
                    onPressed: _isLoading ? null : _sendMessage,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
