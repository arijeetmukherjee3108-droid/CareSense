import 'package:flutter/foundation.dart';

enum SafetyAlertSeverity { allergy, condition }

@immutable
class MedicationSafetyAlert {
  final SafetyAlertSeverity severity;
  final String matchedProfileItem;
  final String matchedDrugTerm;
  final String reason;

  const MedicationSafetyAlert({
    required this.severity,
    required this.matchedProfileItem,
    required this.matchedDrugTerm,
    required this.reason,
  });

  String get alertKey =>
      '${severity.name}:${matchedProfileItem.toLowerCase()}:${matchedDrugTerm.toLowerCase()}';
}

/// Pure, zero-latency local checker matching medicine names against the user's
/// saved Health Profile `drug_allergies` and `health_conditions`.
class MedicationSafetyChecker {
  static const Map<String, List<String>> _allergyClassTerms = {
    'aspirin / nsaids': [
      'aspirin',
      'ecosprin',
      'disprin',
      'ibuprofen',
      'brufen',
      'combiflam',
      'diclofenac',
      'voveran',
      'naproxen',
      'aceclofenac',
      'zerodol',
      'ketorolac',
      'mefenamic',
      'meftal',
      'piroxicam',
      'indomethacin',
      'nimesulide',
    ],
    'penicillin': [
      'penicillin',
      'amoxicillin',
      'augmentin',
      'mox',
      'clavum',
      'ampicillin',
      'piperacillin',
      'cloxacillin',
    ],
    'sulfa drugs': [
      'sulfa',
      'sulfamethoxazole',
      'cotrimoxazole',
      'septran',
      'bactrim',
      'sulfasalazine',
      'sulfadiazine',
    ],
    'cephalosporins': [
      'cephalosporin',
      'cefixime',
      'zifi',
      'taxim',
      'cephalexin',
      'ceftriaxone',
      'monocef',
      'cefuroxime',
      'cefpodoxime',
    ],
  };

  static const Map<String, String> _allergyClassLabels = {
    'aspirin / nsaids': 'Aspirin / NSAIDs',
    'penicillin': 'Penicillin',
    'sulfa drugs': 'Sulfa drugs',
    'cephalosporins': 'Cephalosporins',
  };

  static String? _findMatchingTerm(String drugText, List<String> terms) {
    final normalized = drugText.toLowerCase();
    for (final term in terms) {
      final cleanTerm = term.trim().toLowerCase();
      if (cleanTerm.isEmpty) continue;
      final pattern = RegExp(
        r'(?<![a-z0-9])' + RegExp.escape(cleanTerm) + r'(?![a-z0-9])',
        caseSensitive: false,
      );
      if (pattern.hasMatch(normalized)) {
        return _titleCase(term.trim());
      }
    }
    return null;
  }

  static String _titleCase(String input) {
    if (input.isEmpty) return input;
    return input
        .split(RegExp(r'\s+'))
        .map((w) => w.isEmpty ? w : '${w[0].toUpperCase()}${w.substring(1)}')
        .join(' ');
  }

  static String _resolveAllergyClassKey(String allergy) {
    final lower = allergy.trim().toLowerCase();
    if (lower.contains('nsaid') || lower.contains('aspirin')) {
      return 'aspirin / nsaids';
    }
    if (lower.contains('penicillin')) return 'penicillin';
    if (lower.contains('sulfa')) return 'sulfa drugs';
    if (lower.contains('cephalosporin')) return 'cephalosporins';
    return lower;
  }

  /// Checks [medicineName] against [drugAllergies] and [healthConditions].
  /// Allergy alerts are always sorted before condition cautions.
  static List<MedicationSafetyAlert> check({
    required String medicineName,
    required List<String> drugAllergies,
    required List<String> healthConditions,
  }) {
    final trimmedName = medicineName.trim();
    if (trimmedName.isEmpty) return const [];

    final alerts = <MedicationSafetyAlert>[];
    final seenKeys = <String>{};

    void addAlert(MedicationSafetyAlert alert) {
      final dedupKey =
          '${alert.severity.name}:${alert.matchedProfileItem.toLowerCase()}';
      if (seenKeys.add(dedupKey)) {
        alerts.add(alert);
      }
    }

    // 1. Drug allergies
    for (final rawAllergy in drugAllergies) {
      final allergy = rawAllergy.trim();
      if (allergy.isEmpty || allergy.toLowerCase() == 'none') continue;

      final classKey = _resolveAllergyClassKey(allergy);
      final classTerms = _allergyClassTerms[classKey];
      if (classTerms != null) {
        final matchedTerm = _findMatchingTerm(trimmedName, classTerms);
        if (matchedTerm != null) {
          final displayLabel = _allergyClassLabels[classKey] ?? allergy;
          addAlert(
            MedicationSafetyAlert(
              severity: SafetyAlertSeverity.allergy,
              matchedProfileItem: displayLabel,
              matchedDrugTerm: matchedTerm,
              reason: classKey == 'aspirin / nsaids'
                  ? '$matchedTerm contains an NSAID, which conflicts with your $displayLabel allergy.'
                  : '$matchedTerm belongs to the $displayLabel group, which conflicts with your saved allergy.',
            ),
          );
          continue;
        }
      }

      // Custom allergy match (word-boundary, or substring fallback for >= 4 chars)
      final directMatch = _findMatchingTerm(trimmedName, [allergy]);
      final substringMatch = directMatch == null &&
          allergy.length >= 4 &&
          trimmedName.toLowerCase().contains(allergy.toLowerCase());
      if (directMatch != null || substringMatch) {
        addAlert(
          MedicationSafetyAlert(
            severity: SafetyAlertSeverity.allergy,
            matchedProfileItem: allergy,
            matchedDrugTerm: directMatch ?? _titleCase(allergy),
            reason:
                '$trimmedName matches your saved $allergy allergy. Check with your doctor before taking it.',
          ),
        );
      }
    }

    // 2. Health condition cautions
    final nsaidTerms = _allergyClassTerms['aspirin / nsaids']!;
    for (final rawCondition in healthConditions) {
      final condition = rawCondition.trim();
      if (condition.isEmpty || condition.toLowerCase() == 'none') continue;
      final lowerCond = condition.toLowerCase();

      if (lowerCond.contains('asthma')) {
        final nsaidMatch = _findMatchingTerm(trimmedName, nsaidTerms);
        if (nsaidMatch != null) {
          addAlert(
            MedicationSafetyAlert(
              severity: SafetyAlertSeverity.condition,
              matchedProfileItem: condition,
              matchedDrugTerm: nsaidMatch,
              reason:
                  '$nsaidMatch (an NSAID) can sometimes trigger symptoms in people with $condition.',
            ),
          );
        } else {
          final betaMatch = _findMatchingTerm(trimmedName, const ['propranolol']);
          if (betaMatch != null) {
            addAlert(
              MedicationSafetyAlert(
                severity: SafetyAlertSeverity.condition,
                matchedProfileItem: condition,
                matchedDrugTerm: betaMatch,
                reason:
                    '$betaMatch may tighten airways and worsen $condition symptoms.',
              ),
            );
          }
        }
      } else if (lowerCond.contains('hypertension') ||
          lowerCond.contains('blood pressure')) {
        final decongestantMatch = _findMatchingTerm(
          trimmedName,
          const ['pseudoephedrine', 'phenylephrine'],
        );
        if (decongestantMatch != null) {
          addAlert(
            MedicationSafetyAlert(
              severity: SafetyAlertSeverity.condition,
              matchedProfileItem: condition,
              matchedDrugTerm: decongestantMatch,
              reason:
                  '$decongestantMatch can raise blood pressure — confirm it is safe with $condition.',
            ),
          );
        } else {
          final nsaidMatch = _findMatchingTerm(trimmedName, nsaidTerms);
          if (nsaidMatch != null) {
            addAlert(
              MedicationSafetyAlert(
                severity: SafetyAlertSeverity.condition,
                matchedProfileItem: condition,
                matchedDrugTerm: nsaidMatch,
                reason:
                    'Regular use of $nsaidMatch (an NSAID) can increase blood pressure with $condition.',
              ),
            );
          }
        }
      } else if (lowerCond.contains('diabetes')) {
        final steroidMatch = _findMatchingTerm(
          trimmedName,
          const ['prednisolone', 'dexamethasone'],
        );
        if (steroidMatch != null) {
          addAlert(
            MedicationSafetyAlert(
              severity: SafetyAlertSeverity.condition,
              matchedProfileItem: condition,
              matchedDrugTerm: steroidMatch,
              reason:
                  '$steroidMatch can elevate blood sugar levels — monitor closely with $condition.',
            ),
          );
        }
      }
    }

    alerts.sort((a, b) => a.severity.index.compareTo(b.severity.index));
    return alerts;
  }

  /// Builds a deterministic acknowledgment key tied to the exact medicine name
  /// and matched alerts so editing to another conflicting drug resets approval.
  static String buildAckKey(
    String medicineName,
    List<MedicationSafetyAlert> alerts,
  ) {
    final sortedKeys = alerts.map((a) => a.alertKey).toList()..sort();
    return '${medicineName.trim().toLowerCase()}|${sortedKeys.join(",")}';
  }
}
