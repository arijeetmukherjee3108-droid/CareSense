# CareSense 3-Way Extraction Benchmark — `digital_synthetic`

| Pipeline | Samples | Med P | Med R | Med F1 | Name | Dosage | Sched Type | Slot Doses | Meal | Duration | Exact Match | SOS 0-Alarm | Unclear F1 | p50 (ms) | p95 (ms) | Error/503 |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| A: tesseract_regex | 60 | 98.9% | 48.9% | 65.5% | 93.5% | 93.5% | 60.2% | 72.0% | 50.5% | 63.4% | 39.8% | 18.5% | 46.0% | 772 | 1104 | 0.0% |
| B: ocr_gemini_text | 60 | 99.0% | 99.0% | 99.0% | 96.8% | 85.6% | 97.3% | 84.6% | 97.3% | 72.9% | 60.6% | 100.0% | 63.3% | 4226 | 8302 | 0.0% |
| C: gemini_vision | 60 | 98.4% | 98.4% | 98.4% | 94.1% | 82.3% | 97.3% | 85.6% | 100.0% | 81.3% | 62.6% | 100.0% | 60.9% | 4976 | 13941 | 0.0% |

## Sample Failure Examples

### A: tesseract_regex
- `syn_001` (Shelcal 500): missed_medication
- `syn_001` (Rantac 150): missed_medication
- `syn_002` (Amoxyclav): schedule_type(unsupported_cadence!=needs_review), meal_timing(after_meal!=any), duration_days(5!=None)
- `syn_002` (Paracetamol): schedule_type(daily!=needs_review), slot_doses({'morning': '0.5', 'night': '0.5'}!={})
- `syn_003` (Telma 40): missed_medication
- `syn_003` (Pan-D): missed_medication
- `syn_003` (Glycomet 500): missed_medication
- `syn_003` (Ibuprofen): missed_medication
- `syn_003` (Augmentin 625 Duo): missed_medication
- `syn_004` (Ibuprofen): schedule_type(daily!=needs_review), slot_doses({'morning': '1', 'night': '1'}!={}), meal_timing(before_meal!=any)

### B: ocr_gemini_text
- `syn_001` (Rantac 150): slot_doses({'morning': '1', 'afternoon': '1', 'evening': '1', 'night': '1'}!={'morning': '1', 'night': '1'}), duration_days(5!=None)
- `syn_003` (Telma 40): dosage(40 mg!=None), duration_days(30!=None)
- `syn_003` (Pan-D): slot_doses({'morning': '1', 'afternoon': '0.5', 'night': '1'}!={'morning': '1', 'night': '1'}), duration_days(3!=None)
- `syn_003` (Glycomet 500): duration_days(30!=None)
- `syn_003` (Ibuprofen): slot_doses({'morning': '1', 'afternoon': '0.5', 'night': '1'}!={'morning': '1', 'night': '1'})
- `syn_003` (Augmentin 625 Duo): slot_doses({'morning': '1', 'afternoon': '1', 'evening': '1', 'night': '1'}!={'morning': '1', 'night': '1'}), duration_days(7!=None)
- `syn_004` (Shelcal 500): missed_medication
- `syn_010` (Augmentin 625 Duo): dosage(625mg!=None)
- `syn_010` (Telma 40): dosage(40mg!=None), slot_doses({'morning': '1', 'afternoon': '1', 'evening': '1', 'night': '1'}!={'morning': '1', 'night': '1'}), duration_days(30!=None)
- `syn_010` (Calpol): dosage(250mg!=None), meal_timing(before_meal!=any), duration_days(14!=None)

### C: gemini_vision
- `syn_003` (Pan-D): slot_doses({'morning': '1', 'afternoon': '0.5', 'night': '1'}!={'morning': '1', 'night': '1'})
- `syn_003` (Ibuprofen): slot_doses({'morning': '1', 'afternoon': '0.5', 'night': '1'}!={'morning': '1', 'night': '1'})
- `syn_003` (Augmentin 625 Duo): slot_doses({'morning': '1', 'afternoon': '1', 'evening': '1', 'night': '1'}!={'morning': '1', 'night': '1'})
- `syn_004` (Ibuprofen): slot_doses({'morning': '1', 'night': '1'}!={'morning': '1'})
- `syn_004` (Shelcal 500): slot_doses({'morning': '1', 'afternoon': '0.5', 'night': '1'}!={'morning': '1'}), duration_days(14!=None)
- `syn_005` (Paracetamol): duration_days(7!=None)
- `syn_005` (Ecosprin 75): name(Ecosprin 75!=Ecosprin), duration_days(7!=None)
- `syn_007` (Dolo 650): dosage(650 mg!=None), duration_days(14!=None)
- `syn_007` (Pan-D): dosage(40mg!=None), duration_days(7!=None)
- `syn_007` (Telma 40): dosage(40 mg!=None)
