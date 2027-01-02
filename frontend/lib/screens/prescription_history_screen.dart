import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:frontend/core/home_palette.dart';
import 'package:frontend/core/user_storage.dart';
import 'package:frontend/services/dose_log_service.dart';
import 'package:frontend/services/notification_service.dart';
import 'package:frontend/services/sync_service.dart';
import 'package:frontend/widgets/care_sense_toast.dart';
import 'package:shared_preferences/shared_preferences.dart';

String? _cleanRxText(dynamic value) {
  if (value == null) return null;
  final s = value.toString().trim();
  if (s.isEmpty || s.toLowerCase() == 'null') return null;
  return s;
}

/// Returns cleaned non-null dosage string, or `null` if missing/literal `"null"`.
String? formatPrescriptionDosage(Map med) => _cleanRxText(med['dosage']);

/// Returns compact human-readable schedule label (e.g., `Morning: 1, Afternoon: 1`).
String? formatPrescriptionSchedule(Map med) {
  if (med['slot_doses'] is Map) {
    final slotParts = <String>[];
    final slots = med['slot_doses'] as Map;
    for (final key in const ['morning', 'afternoon', 'evening', 'night']) {
      final val = _cleanRxText(slots[key]);
      if (val != null && val != '0' && val != '0.0') {
        final label = key[0].toUpperCase() + key.substring(1);
        slotParts.add('$label: $val');
      }
    }
    if (slotParts.isNotEmpty) {
      return slotParts.join(', ');
    }
  }
  return _cleanRxText(med['frequency']) ?? _cleanRxText(med['frequency_raw']);
}

/// Formats a saved prescription medication's secondary line cleanly,
/// never printing literal `"null"` for missing dosage or frequency.
String formatPrescriptionMedMeta(Map med) {
  final dosage = formatPrescriptionDosage(med);
  final freq = formatPrescriptionSchedule(med);
  if (dosage != null && freq != null) {
    return '$dosage · $freq';
  }
  if (dosage != null) return dosage;
  if (freq != null) return freq;
  return 'Schedule saved';
}

class PrescriptionHistoryScreen extends StatefulWidget {
  const PrescriptionHistoryScreen({super.key});

  @override
  State<PrescriptionHistoryScreen> createState() =>
      _PrescriptionHistoryScreenState();
}

class _PrescriptionHistoryScreenState extends State<PrescriptionHistoryScreen> {
  static const List<String> _months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];

  final HomePalette _p = HomePalette.active;
  final Set<String> _expandedKeys = <String>{};
  List<Map<String, dynamic>> _history = [];
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadHistory();
  }

  Future<void> _loadHistory() async {
    final prefs = await SharedPreferences.getInstance();
    final existing = prefs.getString(UserStorage.key('saved_prescriptions'));
    if (!mounted) return;
    if (existing != null) {
      final List<dynamic> decoded = jsonDecode(existing);
      final items = decoded.map((e) => Map<String, dynamic>.from(e)).toList();
      items.sort((a, b) => (b['date'] ?? '').compareTo(a['date'] ?? ''));
      setState(() {
        _history = items;
        _isLoading = false;
      });
    } else {
      setState(() {
        _history = [];
        _isLoading = false;
      });
    }
  }

  String _cardKey(Map<String, dynamic> item, int index) {
    final date = (item['date'] ?? '').toString();
    return date.isNotEmpty ? '$date|$index' : 'rx|$index';
  }

  String _formatDateOnly(String? isoString) {
    if (isoString == null || isoString.trim().isEmpty) return 'Unknown date';
    final parsed = DateTime.tryParse(isoString)?.toLocal();
    if (parsed == null) return 'Unknown date';
    return '${parsed.day} ${_months[parsed.month - 1]} ${parsed.year}';
  }

  String _formatTimeOnly(String? isoString) {
    if (isoString == null || isoString.trim().isEmpty) return '';
    final parsed = DateTime.tryParse(isoString)?.toLocal();
    if (parsed == null) return '';
    final hour12 = parsed.hour % 12 == 0 ? 12 : parsed.hour % 12;
    final period = parsed.hour < 12 ? 'AM' : 'PM';
    final min = parsed.minute.toString().padLeft(2, '0');
    return '$hour12:$min $period';
  }

  Future<bool> _confirmDelete({
    required String title,
    required String message,
    String confirmLabel = 'Delete',
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final isDark = Theme.of(dialogContext).brightness == Brightness.dark;
        return AlertDialog(
          backgroundColor: isDark ? const Color(0xFF1E2029) : _p.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(
              color: isDark ? const Color(0xFF2B2E3B) : _p.border,
            ),
          ),
          title: Text(
            title,
            style: TextStyle(
              color: isDark ? const Color(0xFFF4F5F8) : _p.inkPrimary,
              fontWeight: FontWeight.w700,
            ),
          ),
          content: Text(
            message,
            style: TextStyle(
              color: isDark ? const Color(0xFFA8AAB8) : _p.inkSecondary,
              fontSize: 14,
              height: 1.35,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(
                'Cancel',
                style: TextStyle(
                  color: isDark ? const Color(0xFFA8AAB8) : _p.inkSecondary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              style: ElevatedButton.styleFrom(
                backgroundColor: isDark ? const Color(0xFFC93B44) : _p.danger,
                foregroundColor: isDark ? Colors.white : _p.surface,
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
        );
      },
    );
    return confirmed == true;
  }

  Future<void> _cascadeRemoveAssociatedMeds(
    List<Map<String, dynamic>> prescriptions,
  ) async {
    final removedIds = <String>{};
    for (final rx in prescriptions) {
      final meds = rx['medicines'];
      if (meds is! List) continue;
      for (final raw in meds) {
        if (raw is Map) {
          final id = (raw['id'] ?? '').toString().trim();
          if (id.isNotEmpty) removedIds.add(id);
        }
      }
    }
    if (removedIds.isEmpty) return;

    final prefs = await SharedPreferences.getInstance();
    try {
      await prefs.reload();
    } catch (_) {}

    final medsKey = UserStorage.key('saved_medications');
    final rawMedsJson = prefs.getString(medsKey) ?? '[]';
    List<dynamic> savedMeds = [];
    try {
      final decoded = jsonDecode(rawMedsJson);
      if (decoded is List) savedMeds = decoded;
    } catch (_) {}

    final keptMeds = <dynamic>[];
    final removedMeds = <Map>[];
    for (final raw in savedMeds) {
      if (raw is Map) {
        final id = (raw['id'] ?? '').toString().trim();
        if (removedIds.contains(id)) {
          removedMeds.add(raw);
          continue;
        }
      }
      keptMeds.add(raw);
    }

    await prefs.setString(UserStorage.key('saved_medications'), jsonEncode(keptMeds));

    final logs = await DoseLogService.getDoseLogs();
    final keptLogs = logs
        .where(
          (l) => !removedIds.contains((l['medication_id'] ?? '').toString().trim()),
        )
        .toList();
    await prefs.setString(DoseLogService.storageKey, jsonEncode(keptLogs));
    DoseLogService.changesTick.value++;
    SyncService.syncCompletedTick.value++;

    try {
      for (final med in removedMeds) {
        await NotificationService().cancelMedicationAlarms(med);
      }
      await NotificationService().scheduleMedicationReminders(keptMeds);
    } catch (_) {}

    for (final id in removedIds) {
      SyncService.deleteMedicationRemote(id);
    }
  }

  Future<void> _clearHistoryWithConfirm() async {
    final ok = await _confirmDelete(
      title: 'Clear all prescriptions?',
      message:
          'This will remove all saved prescription records along with their '
          'associated active medicines and upcoming reminders.',
      confirmLabel: 'Clear All',
    );
    if (!ok || !mounted) return;
    final toRemove = List<Map<String, dynamic>>.from(_history);
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(UserStorage.key('saved_prescriptions'));
    _expandedKeys.clear();
    await _cascadeRemoveAssociatedMeds(toRemove);
    await _loadHistory();
    if (mounted) {
      showCareSenseToast(
        context,
        'Prescription history cleared',
        bottomOffset: 28,
      );
    }
  }

  Future<void> _deleteItemWithConfirm(int index) async {
    final ok = await _confirmDelete(
      title: 'Delete prescription?',
      message:
          'Remove this prescription and its associated active medicines and '
          'upcoming reminders?',
    );
    if (!ok || !mounted) return;
    final removedRx = _history[index];
    final removedKey = _cardKey(removedRx, index);
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _expandedKeys.remove(removedKey);
      _history.removeAt(index);
    });
    await prefs.setString(
      UserStorage.key('saved_prescriptions'),
      jsonEncode(_history),
    );
    await _cascadeRemoveAssociatedMeds([removedRx]);
    if (mounted) {
      showCareSenseToast(context, 'Prescription removed', bottomOffset: 28);
    }
  }

  void _openImageViewer(File imageFile) {
    HapticFeedback.selectionClick();
    showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.9),
      builder: (dialogContext) => Scaffold(
        backgroundColor: Colors.transparent,
        body: Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                onTap: () => Navigator.pop(dialogContext),
                behavior: HitTestBehavior.opaque,
                child: const SizedBox.expand(),
              ),
            ),
            Center(
              child: InteractiveViewer(
                minScale: 1.0,
                maxScale: 4.5,
                child: Image.file(
                  imageFile,
                  fit: BoxFit.contain,
                  errorBuilder: (_, _, _) => Container(
                    padding: const EdgeInsets.all(24),
                    decoration: BoxDecoration(
                      color: _p.surface,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Text(
                      'Image no longer available on device',
                      style: TextStyle(color: _p.inkSecondary),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              top: MediaQuery.paddingOf(dialogContext).top + 12,
              right: 16,
              child: IconButton(
                onPressed: () => Navigator.pop(dialogContext),
                tooltip: 'Close viewer',
                style: IconButton.styleFrom(
                  backgroundColor: Colors.white.withValues(alpha: 0.16),
                ),
                icon: const Icon(Icons.close_rounded, color: Colors.white),
              ),
            ),
          ],
        ),
      ),
    );
  }

  File? _resolveExistingImage(String? imagePath) {
    if (imagePath == null || imagePath.trim().isEmpty) return null;
    try {
      final file = File(imagePath.trim());
      if (file.existsSync()) return file;
    } catch (_) {}
    return null;
  }

  Widget _buildHeader(BuildContext context, bool isDark) {
    final topPadding = MediaQuery.paddingOf(context).top;
    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(10, topPadding + 8, 12, 14),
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
            child: Text(
              'Prescription History',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: isDark ? Colors.white : _p.inkPrimary,
                fontSize: 20,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.3,
              ),
            ),
          ),
          if (_history.isNotEmpty)
            IconButton(
              icon: Icon(
                Icons.delete_outline_rounded,
                color: isDark ? const Color(0xFFF87171) : _p.danger,
              ),
              tooltip: 'Clear all prescriptions',
              onPressed: _clearHistoryWithConfirm,
            ),
        ],
      ),
    );
  }

  Widget _buildThumbnail(File? imageFile, bool isDark) {
    if (imageFile == null) {
      return Container(
        width: 48,
        height: 48,
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF252834) : _p.accentSoft,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isDark
                ? const Color(0xFF2E3140)
                : _p.border.withValues(alpha: 0.7),
          ),
        ),
        child: Icon(
          Icons.receipt_long_rounded,
          size: 22,
          color: isDark ? const Color(0xFF34C77B) : _p.accentDeep,
        ),
      );
    }

    return GestureDetector(
      onTap: () => _openImageViewer(imageFile),
      child: Tooltip(
        message: 'View prescription image',
        child: Stack(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Image.file(
                imageFile,
                width: 48,
                height: 48,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => Container(
                  width: 48,
                  height: 48,
                  color: isDark ? const Color(0xFF252834) : _p.accentSoft,
                  child: Icon(
                    Icons.receipt_long_rounded,
                    size: 22,
                    color: isDark ? const Color(0xFF34C77B) : _p.accentDeep,
                  ),
                ),
              ),
            ),
            Positioned(
              right: 3,
              bottom: 3,
              child: Container(
                width: 18,
                height: 18,
                decoration: BoxDecoration(
                  color: _p.inkPrimary.withValues(alpha: 0.76),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.zoom_in_rounded,
                  size: 11,
                  color: Colors.white,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCollapsedChips(List<Map> meds, bool isDark) {
    if (meds.isEmpty) {
      return Text(
        'No medicines extracted',
        style: TextStyle(
          color: isDark ? const Color(0xFF8C8F9E) : _p.inkMuted,
          fontSize: 12.5,
          fontWeight: FontWeight.w500,
        ),
      );
    }

    const int maxVisible = 3;
    final visible = meds.take(maxVisible).toList();
    final remaining = meds.length - visible.length;

    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        ...visible.map(
          (med) => Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: isDark ? const Color(0xFF252834) : _p.accentSoft,
              borderRadius: BorderRadius.circular(99),
              border: Border.all(
                color: isDark
                    ? const Color(0xFF343848)
                    : _p.border.withValues(alpha: 0.75),
              ),
            ),
            child: Text(
              _cleanRxText(med['name']) ?? 'Unknown',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: isDark ? const Color(0xFFE4E6EE) : _p.inkPrimary,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
        if (remaining > 0)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: isDark
                  ? const Color(0xFF1A1C24)
                  : const Color(0xFFF4F5EA),
              borderRadius: BorderRadius.circular(99),
              border: Border.all(
                color: isDark
                    ? const Color(0xFF2E3140)
                    : _p.border.withValues(alpha: 0.65),
              ),
            ),
            child: Text(
              '+$remaining more',
              style: TextStyle(
                color: isDark ? const Color(0xFF9A9CA8) : _p.inkSecondary,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildExpandedLedger(List<Map> meds, File? imageFile, bool isDark) {
    if (meds.isEmpty) {
      return Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Text(
          'No medicines extracted.',
          style: TextStyle(
            color: isDark ? const Color(0xFF8C8F9E) : _p.inkMuted,
            fontSize: 13,
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Divider(
          height: 1,
          thickness: 1,
          color: isDark
              ? const Color(0xFF272A36)
              : _p.border.withValues(alpha: 0.7),
        ),
        for (int i = 0; i < meds.length; i++) ...[
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _cleanRxText(meds[i]['name']) ?? 'Unknown',
                        style: TextStyle(
                          color: isDark
                              ? Colors.white
                              : const Color(0xFF14161B),
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (formatPrescriptionDosage(meds[i]) != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          formatPrescriptionDosage(meds[i])!,
                          style: TextStyle(
                            color: isDark
                                ? const Color(0xFF9A9CA8)
                                : _p.inkSecondary,
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (formatPrescriptionSchedule(meds[i]) != null) ...[
                  const SizedBox(width: 12),
                  Flexible(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color:
                            isDark ? const Color(0xFF252834) : _p.accentSoft,
                        borderRadius: BorderRadius.circular(99),
                      ),
                      child: Text(
                        formatPrescriptionSchedule(meds[i])!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: isDark
                              ? const Color(0xFFC8CAD6)
                              : _p.accentDeep,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (i < meds.length - 1)
            Divider(
              height: 1,
              thickness: 1,
              color: isDark
                  ? const Color(0xFF272A36)
                  : _p.border.withValues(alpha: 0.5),
            ),
        ],
        const SizedBox(height: 4),
        if (imageFile != null)
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => _openImageViewer(imageFile),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.open_in_full_rounded,
                    size: 14,
                    color: isDark
                        ? const Color(0xFF34C77B)
                        : const Color(0xFF1F6E43),
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      'View full prescription',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: isDark
                            ? const Color(0xFF34C77B)
                            : const Color(0xFF1F6E43),
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.edit_note_rounded,
                  size: 15,
                  color: isDark
                      ? const Color(0xFF7E8190)
                      : const Color(0xFF848790),
                ),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    'Added manually · No prescription photo',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: isDark
                          ? const Color(0xFF7E8190)
                          : const Color(0xFF848790),
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildPrescriptionCard(
    Map<String, dynamic> item,
    int index,
    bool isDark,
  ) {
    final key = _cardKey(item, index);
    final isExpanded = _expandedKeys.contains(key);
    final rawMeds = item['medicines'] is List ? item['medicines'] as List : [];
    final meds = rawMeds.whereType<Map>().toList();
    final dateStr = item['date']?.toString();
    final timeLabel = _formatTimeOnly(dateStr);
    final medCountLabel =
        meds.length == 1 ? '1 medicine' : '${meds.length} medicines';
    final metaLine =
        timeLabel.isNotEmpty ? '$timeLabel · $medCountLabel' : medCountLabel;
    final imageFile = _resolveExistingImage(item['imagePath']?.toString());

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1E2029) : _p.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isDark
              ? const Color(0xFF2B2E3B)
              : _p.border.withValues(alpha: 0.85),
        ),
        boxShadow: isDark
            ? null
            : [
                BoxShadow(
                  color: _p.inkPrimary.withValues(alpha: 0.035),
                  blurRadius: 12,
                  offset: const Offset(0, 4),
                ),
              ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () {
            HapticFeedback.selectionClick();
            setState(() {
              if (isExpanded) {
                _expandedKeys.remove(key);
              } else {
                _expandedKeys.add(key);
              }
            });
          },
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Compact Header Row
                Row(
                  children: [
                    _buildThumbnail(imageFile, isDark),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _formatDateOnly(dateStr),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: isDark
                                  ? Colors.white
                                  : const Color(0xFF14161B),
                              fontSize: 15.5,
                              fontWeight: FontWeight.w600,
                              letterSpacing: -0.2,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            metaLine,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: isDark
                                  ? const Color(0xFF8C8F9E)
                                  : const Color(0xFF6A6D76),
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Tooltip(
                      message: 'Delete prescription',
                      child: InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: () => _deleteItemWithConfirm(index),
                        child: Padding(
                          padding: const EdgeInsets.all(6),
                          child: Icon(
                            Icons.delete_outline_rounded,
                            color: isDark
                                ? const Color(0xFF7E8190)
                                : _p.inkMuted,
                            size: 19,
                          ),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.all(6),
                      child: AnimatedRotation(
                        turns: isExpanded ? 0.5 : 0.0,
                        duration: const Duration(milliseconds: 200),
                        curve: Curves.easeOutCubic,
                        child: Icon(
                          Icons.keyboard_arrow_down_rounded,
                          color: isDark
                              ? const Color(0xFF6E7180)
                              : _p.inkMuted,
                          size: 20,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                AnimatedCrossFade(
                  duration: const Duration(milliseconds: 220),
                  sizeCurve: Curves.easeOutCubic,
                  crossFadeState: isExpanded
                      ? CrossFadeState.showSecond
                      : CrossFadeState.showFirst,
                  firstChild: _buildCollapsedChips(meds, isDark),
                  secondChild: _buildExpandedLedger(meds, imageFile, isDark),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bottomInset = MediaQuery.paddingOf(context).bottom;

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
              child: _isLoading
                  ? Center(
                      child: CircularProgressIndicator(
                        color: isDark
                            ? const Color(0xFF34C77B)
                            : _p.accentDeep,
                      ),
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
                                    color: isDark
                                        ? const Color(0xFF1E2029)
                                        : _p.surface,
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: isDark
                                          ? const Color(0xFF2B2E3B)
                                          : _p.border,
                                    ),
                                  ),
                                  child: Icon(
                                    Icons.receipt_long_outlined,
                                    size: 28,
                                    color: isDark
                                        ? const Color(0xFF34C77B)
                                        : _p.accentDeep,
                                  ),
                                ),
                                const SizedBox(height: 14),
                                Text(
                                  'No prescriptions yet',
                                  style: TextStyle(
                                    color:
                                        isDark ? Colors.white : _p.inkPrimary,
                                    fontSize: 16.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  'Upload a prescription to keep a record of your scans here.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: isDark
                                        ? const Color(0xFF9A9CA8)
                                        : _p.inkSecondary,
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
                          itemBuilder: (context, index) =>
                              _buildPrescriptionCard(
                            _history[index],
                            index,
                            isDark,
                          ),
                        ),
            ),
          ],
        ),
      ),
    );
  }
}
