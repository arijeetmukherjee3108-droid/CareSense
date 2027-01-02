import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class QuickLogDoseEntry {
  final String medicationId;
  final String name;
  final String? dosage;
  final String slot;
  final String slotLabel;
  final String doseAmount;
  final String quantityLabel;
  final String status; // 'taken' | 'skipped' | 'snoozed' | 'pending'

  const QuickLogDoseEntry({
    required this.medicationId,
    required this.name,
    this.dosage,
    required this.slot,
    required this.slotLabel,
    required this.doseAmount,
    required this.quantityLabel,
    required this.status,
  });

  String get key => '$medicationId|$slot';
  bool get isTaken => status == 'taken';
  bool get isSkipped => status == 'skipped';
  bool get isPending => !isTaken && !isSkipped;

  String get subtitle {
    final trimmedDosage = dosage?.trim() ?? '';
    if (trimmedDosage.isNotEmpty) {
      return '$trimmedDosage · $quantityLabel';
    }
    return quantityLabel;
  }

  QuickLogDoseEntry copyWith({String? status}) {
    return QuickLogDoseEntry(
      medicationId: medicationId,
      name: name,
      dosage: dosage,
      slot: slot,
      slotLabel: slotLabel,
      doseAmount: doseAmount,
      quantityLabel: quantityLabel,
      status: status ?? this.status,
    );
  }
}

Future<void> showQuickLogDoseSheet({
  required BuildContext context,
  required String slotHeader,
  required List<QuickLogDoseEntry> initialEntries,
  required Future<void> Function(QuickLogDoseEntry entry, String status)
      onLogSingle,
  required Future<void> Function(List<QuickLogDoseEntry> pendingEntries)
      onMarkAllTaken,
  ValueNotifier<({String key, String status})?>? revertNotifier,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (_) => QuickLogDoseSheet(
      slotHeader: slotHeader,
      initialEntries: initialEntries,
      onLogSingle: onLogSingle,
      onMarkAllTaken: onMarkAllTaken,
      revertNotifier: revertNotifier,
    ),
  );
}

class QuickLogDoseSheet extends StatefulWidget {
  final String slotHeader;
  final List<QuickLogDoseEntry> initialEntries;
  final Future<void> Function(QuickLogDoseEntry entry, String status)
      onLogSingle;
  final Future<void> Function(List<QuickLogDoseEntry> pendingEntries)
      onMarkAllTaken;
  final ValueNotifier<({String key, String status})?>? revertNotifier;

  const QuickLogDoseSheet({
    super.key,
    required this.slotHeader,
    required this.initialEntries,
    required this.onLogSingle,
    required this.onMarkAllTaken,
    this.revertNotifier,
  });

  @override
  State<QuickLogDoseSheet> createState() => _QuickLogDoseSheetState();
}

class _QuickLogDoseSheetState extends State<QuickLogDoseSheet> {
  late final List<QuickLogDoseEntry> _entries;
  final Set<String> _busyKeys = {};
  bool _isBatchSaving = false;

  @override
  void initState() {
    super.initState();
    _entries = List<QuickLogDoseEntry>.from(widget.initialEntries);
    widget.revertNotifier?.addListener(_onRevertEvent);
  }

  void _onRevertEvent() {
    final evt = widget.revertNotifier?.value;
    if (evt == null || !mounted) return;
    setState(() {
      for (var i = 0; i < _entries.length; i++) {
        if (_entries[i].key == evt.key) {
          _entries[i] = _entries[i].copyWith(status: evt.status);
        }
      }
    });
  }

  @override
  void dispose() {
    widget.revertNotifier?.removeListener(_onRevertEvent);
    super.dispose();
  }

  IconData _iconForEntry(QuickLogDoseEntry entry) {
    final hay = '${entry.name} ${entry.dosage ?? ''} ${entry.quantityLabel}'
        .toLowerCase();
    if (hay.contains('drop')) return Icons.water_drop_outlined;
    if (hay.contains('syrup') ||
        hay.contains('liquid') ||
        hay.contains('suspension') ||
        hay.contains('ml')) {
      return Icons.medication_liquid_outlined;
    }
    if (hay.contains('inject') || hay.contains('insulin')) {
      return Icons.vaccines_outlined;
    }
    return Icons.medication_outlined;
  }

  Future<void> _handleSingle(QuickLogDoseEntry entry, String status) async {
    if (_isBatchSaving || _busyKeys.contains(entry.key)) return;
    HapticFeedback.mediumImpact();
    setState(() => _busyKeys.add(entry.key));
    try {
      await widget.onLogSingle(entry, status);
      if (!mounted) return;
      setState(() {
        for (var i = 0; i < _entries.length; i++) {
          if (_entries[i].key == entry.key) {
            _entries[i] = _entries[i].copyWith(status: status);
          }
        }
      });
    } finally {
      if (mounted) {
        setState(() => _busyKeys.remove(entry.key));
      }
    }
  }

  Future<void> _handleMarkAll() async {
    final pending = _entries.where((e) => e.isPending).toList();
    if (_isBatchSaving || pending.isEmpty) return;
    HapticFeedback.mediumImpact();
    setState(() => _isBatchSaving = true);
    try {
      await widget.onMarkAllTaken(pending);
      if (mounted) {
        Navigator.pop(context);
      }
    } finally {
      if (mounted) {
        setState(() => _isBatchSaving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.78;

    final pendingEntries = _entries.where((e) => e.isPending).toList();
    final loggedEntries = _entries.where((e) => !e.isPending).toList();
    final totalCount = _entries.length;
    final loggedCount = loggedEntries.length;
    final progress = totalCount == 0 ? 0.0 : loggedCount / totalCount;
    final showStickyFooter = pendingEntries.length >= 2;
    final allDone = pendingEntries.isEmpty && totalCount > 0;

    // Palette
    final sheetBg = isDark ? const Color(0xFF16171D) : const Color(0xFFFAF9F4);
    final topBorder =
        isDark ? const Color(0xFF2B2D38) : const Color(0xFFE6E4DA);
    final handleColor =
        isDark ? const Color(0xFF3A3D4C) : const Color(0xFFD5D3C8);
    final titleColor =
        isDark ? const Color(0xFFFFFFFF) : const Color(0xFF1B2B21);
    final subColor =
        isDark ? const Color(0xFF9A9AA6) : const Color(0xFF5D6A61);
    final closeBg = isDark ? const Color(0xFF22242C) : const Color(0xFFEFECE3);
    final closeIcon =
        isDark ? const Color(0xFF8E909E) : const Color(0xFF6B726D);
    final trackColor =
        isDark ? const Color(0xFF252730) : const Color(0xFFE8E6DC);
    final fillColor =
        isDark ? const Color(0xFF34C77B) : const Color(0xFF2F6B48);

    final pendingGroupBg =
        isDark ? const Color(0xFF1E2028) : const Color(0xFFFFFFFF);
    final pendingGroupBorder =
        isDark ? const Color(0xFF2A2C36) : const Color(0xFFE8E6DC);
    final dividerColor =
        isDark ? const Color(0xFF2A2C36) : const Color(0xFFE8E6DC);
    final iconBadgeBg =
        isDark ? const Color(0xFF272A34) : const Color(0xFFF0EFE7);
    final iconBadgeFg =
        isDark ? const Color(0xFFB4B6C2) : const Color(0xFF4D6B4B);

    final skipTextColor =
        isDark ? const Color(0xFF9A9CA8) : const Color(0xFF6E7771);
    final takePillBg =
        isDark ? const Color(0xFF1E844E) : const Color(0xFF1B2B21);
    final takePillFg = const Color(0xFFFFFFFF);

    final loggedLabelColor =
        isDark ? const Color(0xFF767886) : const Color(0xFF7A817C);
    final loggedGroupBg =
        isDark ? const Color(0xFF1A1B21) : const Color(0xFFF4F3EC);
    final loggedDividerColor =
        isDark ? const Color(0xFF252730) : const Color(0xFFE5E3D8);
    final skippedColor =
        isDark ? const Color(0xFF7A7C8A) : const Color(0xFF7A7C8A);

    final footerDivider =
        isDark ? const Color(0xFF252730) : const Color(0xFFE8E6DC);
    final doneBg = isDark
        ? const Color(0xFF34C77B).withValues(alpha: 0.12)
        : const Color(0xFFE7F0E8);

    final progressLabel =
        allDone ? 'All doses logged' : '$loggedCount of $totalCount logged';

    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: Container(
        padding: const EdgeInsets.only(top: 1),
        decoration: BoxDecoration(
          color: topBorder,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        ),
        child: Container(
          decoration: BoxDecoration(
            color: sheetBg,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(27)),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Handle + Header + Animated Progress Bar
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 10, 20, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Center(
                      child: Container(
                        width: 36,
                        height: 4,
                        decoration: BoxDecoration(
                          color: handleColor,
                          borderRadius: BorderRadius.circular(99),
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                widget.slotHeader,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: titleColor,
                                  fontSize: 19,
                                  fontWeight: FontWeight.w600,
                                  letterSpacing: -0.3,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                progressLabel,
                                style: TextStyle(
                                  color: allDone ? fillColor : subColor,
                                  fontSize: 13,
                                  fontWeight: allDone
                                      ? FontWeight.w600
                                      : FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 12),
                        GestureDetector(
                          onTap: () => Navigator.pop(context),
                          child: Container(
                            width: 32,
                            height: 32,
                            decoration: BoxDecoration(
                              color: closeBg,
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              Icons.close_rounded,
                              size: 18,
                              color: closeIcon,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(99),
                      child: SizedBox(
                        height: 4,
                        width: double.infinity,
                        child: ColoredBox(
                          color: trackColor,
                          child: TweenAnimationBuilder<double>(
                            tween: Tween<double>(begin: progress, end: progress),
                            duration: const Duration(milliseconds: 280),
                            curve: Curves.easeOutCubic,
                            builder: (_, value, _) => FractionallySizedBox(
                              alignment: Alignment.centerLeft,
                              widthFactor: value.clamp(0.0, 1.0),
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: fillColor,
                                  borderRadius: BorderRadius.circular(99),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              // Scrollable grouped content
              Flexible(
                child: SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(
                    20,
                    2,
                    20,
                    showStickyFooter ? 16 : (bottomInset + 20),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (allDone) ...[
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 12,
                          ),
                          decoration: BoxDecoration(
                            color: doneBg,
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                Icons.check_circle_rounded,
                                size: 20,
                                color: fillColor,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  'All done for this slot',
                                  style: TextStyle(
                                    color: titleColor,
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),
                      ],

                      // Pending inset group
                      if (pendingEntries.isNotEmpty)
                        Container(
                          decoration: BoxDecoration(
                            color: pendingGroupBg,
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(color: pendingGroupBorder),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: Column(
                            children: [
                              for (var i = 0; i < pendingEntries.length; i++) ...[
                                if (i > 0)
                                  Divider(
                                    height: 0.5,
                                    thickness: 0.5,
                                    indent: 60,
                                    endIndent: 14,
                                    color: dividerColor,
                                  ),
                                _buildPendingRow(
                                  pendingEntries[i],
                                  titleColor: titleColor,
                                  subColor: subColor,
                                  iconBadgeBg: iconBadgeBg,
                                  iconBadgeFg: iconBadgeFg,
                                  skipTextColor: skipTextColor,
                                  takePillBg: takePillBg,
                                  takePillFg: takePillFg,
                                ),
                              ],
                            ],
                          ),
                        ),

                      // Logged section (lower visual weight, only when >=1 logged)
                      if (loggedEntries.isNotEmpty) ...[
                        SizedBox(height: pendingEntries.isNotEmpty ? 18 : 0),
                        Padding(
                          padding: const EdgeInsets.only(left: 4, bottom: 8),
                          child: Text(
                            'LOGGED · ${loggedEntries.length}',
                            style: TextStyle(
                              color: loggedLabelColor,
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.9,
                            ),
                          ),
                        ),
                        Opacity(
                          opacity: 0.72,
                          child: Container(
                            decoration: BoxDecoration(
                              color: loggedGroupBg,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(color: loggedDividerColor),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: Column(
                              children: [
                                for (var i = 0;
                                    i < loggedEntries.length;
                                    i++) ...[
                                  if (i > 0)
                                    Divider(
                                      height: 0.5,
                                      thickness: 0.5,
                                      indent: 14,
                                      endIndent: 14,
                                      color: loggedDividerColor,
                                    ),
                                  _buildLoggedRow(
                                    loggedEntries[i],
                                    titleColor: titleColor,
                                    subColor: subColor,
                                    takenColor: fillColor,
                                    skippedColor: skippedColor,
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),

              // Sticky footer for batch action (2+ pending)
              if (showStickyFooter)
                Container(
                  width: double.infinity,
                  padding: EdgeInsets.fromLTRB(20, 12, 20, bottomInset + 20),
                  decoration: BoxDecoration(
                    color: sheetBg,
                    border: Border(
                      top: BorderSide(color: footerDivider, width: 0.5),
                    ),
                  ),
                  child: SizedBox(
                    width: double.infinity,
                    height: isDark ? 52 : 50,
                    child: isDark
                        ? DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: _isBatchSaving
                                  ? null
                                  : const LinearGradient(
                                      begin: Alignment.topCenter,
                                      end: Alignment.bottomCenter,
                                      colors: [
                                        Color(0xFF1E844E),
                                        Color(0xFF16693D),
                                      ],
                                    ),
                              color: _isBatchSaving
                                  ? const Color(0xFF1F222B)
                                  : null,
                              borderRadius: BorderRadius.circular(16),
                            ),
                            child: Material(
                              color: Colors.transparent,
                              child: InkWell(
                                borderRadius: BorderRadius.circular(16),
                                onTap:
                                    _isBatchSaving ? null : _handleMarkAll,
                                child: Center(
                                  child: _isBatchSaving
                                      ? const SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: Color(0xFFFFFFFF),
                                          ),
                                        )
                                      : const Text(
                                          'Mark all taken',
                                          style: TextStyle(
                                            color: Color(0xFFFFFFFF),
                                            fontSize: 15,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                ),
                              ),
                            ),
                          )
                        : ElevatedButton(
                            onPressed: _isBatchSaving ? null : _handleMarkAll,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: takePillBg,
                              foregroundColor: takePillFg,
                              elevation: 0,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                            child: _isBatchSaving
                                ? SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: takePillFg,
                                    ),
                                  )
                                : const Text(
                                    'Mark all taken',
                                    style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                          ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPendingRow(
    QuickLogDoseEntry entry, {
    required Color titleColor,
    required Color subColor,
    required Color iconBadgeBg,
    required Color iconBadgeFg,
    required Color skipTextColor,
    required Color takePillBg,
    required Color takePillFg,
  }) {
    final isBusy = _isBatchSaving || _busyKeys.contains(entry.key);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: iconBadgeBg,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              _iconForEntry(entry),
              size: 18,
              color: iconBadgeFg,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  entry.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: titleColor,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  entry.subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: subColor,
                    fontSize: 12.5,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          TextButton(
            onPressed: isBusy ? null : () => _handleSingle(entry, 'skipped'),
            style: TextButton.styleFrom(
              foregroundColor: skipTextColor,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              minimumSize: const Size(0, 32),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text(
              'Skip',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          const SizedBox(width: 4),
          GestureDetector(
            onTap: isBusy ? null : () => _handleSingle(entry, 'taken'),
            child: AnimatedOpacity(
              duration: const Duration(milliseconds: 120),
              opacity: isBusy ? 0.55 : 1.0,
              child: Container(
                height: 34,
                padding: const EdgeInsets.symmetric(horizontal: 15),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: takePillBg,
                  borderRadius: BorderRadius.circular(99),
                ),
                child: Text(
                  'Take',
                  style: TextStyle(
                    color: takePillFg,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLoggedRow(
    QuickLogDoseEntry entry, {
    required Color titleColor,
    required Color subColor,
    required Color takenColor,
    required Color skippedColor,
  }) {
    final isSkipped = entry.isSkipped;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  entry.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: isSkipped ? skippedColor : titleColor,
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    decoration:
                        isSkipped ? TextDecoration.lineThrough : null,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  entry.subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: subColor,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          if (entry.isTaken)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.check_rounded,
                  size: 14,
                  color: takenColor,
                ),
                const SizedBox(width: 3),
                Text(
                  'Taken',
                  style: TextStyle(
                    color: takenColor,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            )
          else
            Text(
              'Skipped',
              style: TextStyle(
                color: skippedColor,
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
              ),
            ),
        ],
      ),
    );
  }
}
