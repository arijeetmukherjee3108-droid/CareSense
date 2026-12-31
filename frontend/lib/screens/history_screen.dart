import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:frontend/core/home_palette.dart';
import 'package:frontend/services/history_service.dart';
import 'package:frontend/widgets/care_sense_toast.dart';

class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key});

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  static const Map<String, String> _classNames = {
    'nv': 'Melanocytic Nevus',
    'mel': 'Melanoma',
    'bkl': 'Benign Keratosis-like Lesion',
    'bcc': 'Basal Cell Carcinoma',
    'akiec': 'Actinic Keratoses',
    'vasc': 'Vascular Lesion',
    'df': 'Dermatofibroma',
  };

  static const List<String> _months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];

  final HomePalette _p = HomePalette.active;
  List<Map<String, dynamic>> _history = [];
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadHistory();
  }

  Future<void> _loadHistory() async {
    final history = await HistoryService.getHistory();
    if (!mounted) return;
    setState(() {
      _history = history;
      _isLoading = false;
    });
  }

  String _formatDate(String? isoString) {
    if (isoString == null || isoString.trim().isEmpty) return 'Unknown date';
    final parsed = DateTime.tryParse(isoString)?.toLocal();
    if (parsed == null) return 'Unknown date';
    final hour12 = parsed.hour % 12 == 0 ? 12 : parsed.hour % 12;
    final period = parsed.hour < 12 ? 'AM' : 'PM';
    final min = parsed.minute.toString().padLeft(2, '0');
    return '${parsed.day} ${_months[parsed.month - 1]} ${parsed.year} · $hour12:$min $period';
  }

  Future<bool> _confirmDelete({
    required String title,
    required String message,
    String confirmLabel = 'Delete',
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: _p.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: _p.border),
        ),
        title: Text(
          title,
          style: TextStyle(color: _p.inkPrimary, fontWeight: FontWeight.w700),
        ),
        content: Text(
          message,
          style: TextStyle(color: _p.inkSecondary, fontSize: 14, height: 1.35),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(
              'Cancel',
              style: TextStyle(
                color: _p.inkSecondary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: _p.danger,
              foregroundColor: _p.surface,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
            child: Text(
              confirmLabel,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  Future<void> _deleteItemWithConfirm(int index, String displayName) async {
    final ok = await _confirmDelete(
      title: 'Delete screening?',
      message: 'Remove the $displayName screening record from your history?',
    );
    if (!ok || !mounted) return;
    await HistoryService.deleteItem(index);
    await _loadHistory();
    if (mounted) {
      showCareSenseToast(context, 'Screening removed', bottomOffset: 28);
    }
  }

  Future<void> _clearAllWithConfirm() async {
    final ok = await _confirmDelete(
      title: 'Clear all screenings?',
      message:
          'This will remove all saved skin screening records from this device.',
      confirmLabel: 'Clear All',
    );
    if (!ok || !mounted) return;
    await HistoryService.clearHistory();
    await _loadHistory();
    if (mounted) {
      showCareSenseToast(
        context,
        'Screening history cleared',
        bottomOffset: 28,
      );
    }
  }

  Widget _buildHeader(BuildContext context) {
    final topPadding = MediaQuery.paddingOf(context).top;
    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(10, topPadding + 8, 12, 14),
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
            child: Text(
              'Screening History',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: _p.inkPrimary,
                fontSize: 20,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.3,
              ),
            ),
          ),
          if (_history.isNotEmpty)
            IconButton(
              icon: Icon(Icons.delete_outline_rounded, color: _p.danger),
              tooltip: 'Clear all screenings',
              onPressed: _clearAllWithConfirm,
            ),
        ],
      ),
    );
  }

  Widget _buildThumbnail(Map<String, dynamic> item) {
    final placeholder = Container(
      width: 64,
      height: 64,
      decoration: BoxDecoration(
        color: _p.accentSoft,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _p.border),
      ),
      child: Icon(Icons.biotech_outlined, size: 26, color: _p.accentDeep),
    );

    final imagePath = (item['imagePath'] ?? item['image_path'] ?? '').toString().trim();
    if (imagePath.isNotEmpty) {
      final file = File(imagePath);
      if (file.existsSync()) {
        return ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: Image.file(
            file,
            width: 64,
            height: 64,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => placeholder,
          ),
        );
      }
    }

    final heatmapB64 = (item['heatmapBase64'] ?? item['gradcam_image'] ?? '').toString().trim();
    if (heatmapB64.isNotEmpty) {
      try {
        final bytes = base64Decode(heatmapB64);
        if (bytes.isNotEmpty) {
          return ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: Image.memory(
              bytes,
              width: 64,
              height: 64,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => placeholder,
            ),
          );
        }
      } catch (_) {}
    }

    return placeholder;
  }

  _RiskBadgeStyle _resolveRiskStyle(String riskTier, double confidence) {
    final lower = riskTier.toLowerCase();
    if (lower.contains('high')) {
      return const _RiskBadgeStyle(
        label: 'High Risk',
        bg: Color(0xFFF9EAEA),
        fg: Color(0xFFB84A4A),
      );
    }
    if (lower.contains('moderate') || confidence < 0.65) {
      return const _RiskBadgeStyle(
        label: 'Moderate / Review',
        bg: Color(0xFFFDF3E1),
        fg: Color(0xFF9A6316),
      );
    }
    return const _RiskBadgeStyle(
      label: 'Low / Benign',
      bg: Color(0xFFE6EFE4),
      fg: Color(0xFF3F7D58),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.paddingOf(context).bottom;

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
              child: _isLoading
                  ? Center(
                      child: CircularProgressIndicator(color: _p.accentDeep),
                    )
                  : _history.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(32),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 60,
                                  height: 60,
                                  decoration: BoxDecoration(
                                    color: _p.surface,
                                    shape: BoxShape.circle,
                                    border: Border.all(color: _p.border),
                                  ),
                                  child: Icon(
                                    Icons.history_rounded,
                                    size: 28,
                                    color: _p.accentDeep,
                                  ),
                                ),
                                const SizedBox(height: 14),
                                Text(
                                  'No past screenings yet',
                                  style: TextStyle(
                                    color: _p.inkPrimary,
                                    fontSize: 16.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  'Run your first skin spot check to see saved results here.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: _p.inkSecondary,
                                    fontSize: 13.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        )
                      : ListView.builder(
                          physics: const BouncingScrollPhysics(
                            parent: AlwaysScrollableScrollPhysics(),
                          ),
                          padding: EdgeInsets.fromLTRB(
                            16,
                            14,
                            16,
                            32 + bottomInset,
                          ),
                          itemCount: _history.length,
                          itemBuilder: (context, index) {
                            final item = _history[index];
                            final predKey =
                                (item['prediction'] ?? '').toString().toLowerCase();
                            final displayName = _classNames[predKey] ??
                                (item['prediction'] ?? 'Unknown')
                                    .toString()
                                    .toUpperCase();
                            final conf = item['confidence'] is num
                                ? (item['confidence'] as num).toDouble()
                                : 0.0;
                            final risk = _resolveRiskStyle(
                              (item['riskTier'] ?? '').toString(),
                              conf,
                            );

                            return Container(
                              margin: const EdgeInsets.only(bottom: 12),
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                color: _p.surface,
                                borderRadius: BorderRadius.circular(20),
                                border: Border.all(color: _p.border),
                                boxShadow: [
                                  BoxShadow(
                                    color: _p.inkPrimary.withValues(alpha: 0.035),
                                    blurRadius: 12,
                                    offset: const Offset(0, 4),
                                  ),
                                ],
                              ),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  _buildThumbnail(item),
                                  const SizedBox(width: 13),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Expanded(
                                              child: Text(
                                                displayName,
                                                maxLines: 2,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  color: _p.inkPrimary,
                                                  fontSize: 15.5,
                                                  fontWeight: FontWeight.w800,
                                                  height: 1.2,
                                                ),
                                              ),
                                            ),
                                            IconButton(
                                              icon: Icon(
                                                Icons.delete_outline_rounded,
                                                size: 19,
                                                color: _p.inkMuted,
                                              ),
                                              padding: EdgeInsets.zero,
                                              constraints: const BoxConstraints(
                                                minWidth: 30,
                                                minHeight: 30,
                                              ),
                                              tooltip: 'Delete screening',
                                              onPressed: () =>
                                                  _deleteItemWithConfirm(
                                                index,
                                                displayName,
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 6),
                                        Wrap(
                                          spacing: 6,
                                          runSpacing: 6,
                                          children: [
                                            Container(
                                              padding: const EdgeInsets.symmetric(
                                                horizontal: 9,
                                                vertical: 3,
                                              ),
                                              decoration: BoxDecoration(
                                                color: risk.bg,
                                                borderRadius:
                                                    BorderRadius.circular(99),
                                              ),
                                              child: Text(
                                                risk.label,
                                                style: TextStyle(
                                                  color: risk.fg,
                                                  fontSize: 11.5,
                                                  fontWeight: FontWeight.w700,
                                                ),
                                              ),
                                            ),
                                            Container(
                                              padding: const EdgeInsets.symmetric(
                                                horizontal: 9,
                                                vertical: 3,
                                              ),
                                              decoration: BoxDecoration(
                                                color: _p.accentSoft,
                                                borderRadius:
                                                    BorderRadius.circular(99),
                                              ),
                                              child: Text(
                                                '${(conf * 100).toStringAsFixed(1)}% match',
                                                style: TextStyle(
                                                  color: _p.inkPrimary,
                                                  fontSize: 11.5,
                                                  fontWeight: FontWeight.w600,
                                                  fontFeatures: const [
                                                    FontFeature.tabularFigures(),
                                                  ],
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 8),
                                        Text(
                                          _formatDate(item['date']?.toString()),
                                          style: TextStyle(
                                            color: _p.inkMuted,
                                            fontSize: 12,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RiskBadgeStyle {
  final String label;
  final Color bg;
  final Color fg;

  const _RiskBadgeStyle({
    required this.label,
    required this.bg,
    required this.fg,
  });
}
