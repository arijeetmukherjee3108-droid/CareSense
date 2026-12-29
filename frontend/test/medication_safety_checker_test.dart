import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/medication_safety_checker.dart';

void main() {
  group('MedicationSafetyChecker', () {
    test('detects Indian NSAID brands against Aspirin / NSAIDs allergy', () {
      for (final drug in ['Combiflam', 'Brufen 400', 'Disprin']) {
        final alerts = MedicationSafetyChecker.check(
          medicineName: drug,
          drugAllergies: const ['Aspirin / NSAIDs'],
          healthConditions: const [],
        );
        expect(alerts, hasLength(1), reason: 'Expected alert for $drug');
        expect(alerts.first.severity, SafetyAlertSeverity.allergy);
        expect(alerts.first.matchedProfileItem, 'Aspirin / NSAIDs');
      }
    });

    test('detects penicillin, sulfa, and cephalosporin Indian brands', () {
      expect(
        MedicationSafetyChecker.check(
          medicineName: 'Augmentin 625',
          drugAllergies: const ['Penicillin'],
          healthConditions: const [],
        ).first.matchedProfileItem,
        'Penicillin',
      );
      expect(
        MedicationSafetyChecker.check(
          medicineName: 'Septran DS',
          drugAllergies: const ['Sulfa drugs'],
          healthConditions: const [],
        ).first.matchedProfileItem,
        'Sulfa drugs',
      );
      expect(
        MedicationSafetyChecker.check(
          medicineName: 'Zifi 200',
          drugAllergies: const ['Cephalosporins'],
          healthConditions: const [],
        ).first.matchedProfileItem,
        'Cephalosporins',
      );
    });

    test('detects custom allergy case-insensitively', () {
      final alerts = MedicationSafetyChecker.check(
        medicineName: 'METFORMIN SR 500',
        drugAllergies: const ['metformin'],
        healthConditions: const [],
      );
      expect(alerts, hasLength(1));
      expect(alerts.first.severity, SafetyAlertSeverity.allergy);
      expect(alerts.first.matchedProfileItem, 'metformin');
    });

    test('detects condition cautions for Asthma, Hypertension, and Diabetes', () {
      final asthma = MedicationSafetyChecker.check(
        medicineName: 'Propranolol 40',
        drugAllergies: const ['None'],
        healthConditions: const ['Asthma'],
      );
      expect(asthma, hasLength(1));
      expect(asthma.first.severity, SafetyAlertSeverity.condition);
      expect(asthma.first.matchedProfileItem, 'Asthma');

      final htn = MedicationSafetyChecker.check(
        medicineName: 'Pseudoephedrine 60',
        drugAllergies: const [],
        healthConditions: const ['Hypertension'],
      );
      expect(htn, hasLength(1));
      expect(htn.first.severity, SafetyAlertSeverity.condition);

      final diabetes = MedicationSafetyChecker.check(
        medicineName: 'Prednisolone 10mg',
        drugAllergies: const [],
        healthConditions: const ['Diabetes'],
      );
      expect(diabetes, hasLength(1));
      expect(diabetes.first.severity, SafetyAlertSeverity.condition);
    });

    test('returns empty list for safe medicines', () {
      expect(
        MedicationSafetyChecker.check(
          medicineName: 'Thyronorm 50 mcg',
          drugAllergies: const ['Aspirin / NSAIDs', 'Penicillin'],
          healthConditions: const ['Asthma', 'Hypertension'],
        ),
        isEmpty,
      );
      expect(
        MedicationSafetyChecker.check(
          medicineName: 'Paracetamol 650',
          drugAllergies: const ['Aspirin / NSAIDs'],
          healthConditions: const ['Asthma'],
        ),
        isEmpty,
      );
    });
  });
}
