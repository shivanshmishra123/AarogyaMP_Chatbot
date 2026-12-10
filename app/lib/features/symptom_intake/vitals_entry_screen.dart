// AarogyaMP — Vitals Entry Screen (M1 / M3 — Person C)
// Aligned with Stitch UI Screen 8: projects/5690353454197586822/screens/989cc0db409a4dc887f11c04064d20a2
// Reference §6: temperature_f, heart_rate_bpm, systolic_bp, diastolic_bp, spo2_pct

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../core/theme/app_theme.dart';
import '../../core/services/assessment_service.dart';
import '../../core/providers/auth_provider.dart';
import '../../core/providers/locale_provider.dart';
import '../../core/router/app_router.dart';
import '../../widgets/shared_widgets.dart';
import 'symptom_input_screens.dart' show IntakeStepper;

class VitalsEntryScreen extends ConsumerStatefulWidget {
  final String rawText;
  final String inputMode;

  const VitalsEntryScreen({
    super.key,
    required this.rawText,
    required this.inputMode,
  });

  @override
  ConsumerState<VitalsEntryScreen> createState() => _VitalsEntryScreenState();
}

class _VitalsEntryScreenState extends ConsumerState<VitalsEntryScreen> {
  final _formKey = GlobalKey<FormState>();
  final _tempController = TextEditingController();
  final _bpSysController = TextEditingController();
  final _bpDiaController = TextEditingController();
  final _hrController = TextEditingController();
  final _spo2Controller = TextEditingController();
  final _ageController = TextEditingController();
  final _durationController = TextEditingController();

  String _tempUnit = 'F'; // 'F' or 'C'
  bool _isLoading = false;

  @override
  void dispose() {
    _tempController.dispose();
    _bpSysController.dispose();
    _bpDiaController.dispose();
    _hrController.dispose();
    _spo2Controller.dispose();
    _ageController.dispose();
    _durationController.dispose();
    super.dispose();
  }

  void _adjustTemp(double delta) {
    final parsed = double.tryParse(_tempController.text.trim());
    if (parsed == null) return;
    HapticFeedback.selectionClick();
    double current = parsed + delta;
    setState(() {
      _tempController.text = current.toStringAsFixed(1);
    });
  }

  void _toggleTempUnit(String unit) {
    if (_tempUnit == unit) return;
    HapticFeedback.selectionClick();
    double? val = double.tryParse(_tempController.text);
    setState(() {
      _tempUnit = unit;
      if (val != null) {
        if (unit == 'C') {
          // F to C
          _tempController.text = (((val - 32) * 5) / 9).toStringAsFixed(1);
        } else {
          // C to F
          _tempController.text = (((val * 9) / 5) + 32).toStringAsFixed(1);
        }
      }
    });
  }

  void _adjustPulse(int delta) {
    final parsed = int.tryParse(_hrController.text.trim());
    if (parsed == null) return;
    HapticFeedback.selectionClick();
    int current = parsed;
    current = (current + delta).clamp(30, 220);
    setState(() {
      _hrController.text = current.toString();
    });
  }

  void _adjustSpo2(int delta) {
    final parsed = int.tryParse(_spo2Controller.text.trim());
    if (parsed == null) return;
    HapticFeedback.selectionClick();
    int current = parsed;
    current = (current + delta).clamp(60, 100);
    setState(() {
      _spo2Controller.text = current.toString();
    });
  }

  Map<String, dynamic> _buildVitals() {
    final vitals = <String, dynamic>{};
    if (_tempController.text.isNotEmpty) {
      double? temp = double.tryParse(_tempController.text);
      if (temp != null) {
        // Convert to F for backend schema if recorded in C
        if (_tempUnit == 'C') {
          temp = ((temp * 9) / 5) + 32;
        }
        vitals['temperature_f'] = temp;
      }
    }
    if (_hrController.text.isNotEmpty) {
      vitals['heart_rate_bpm'] = int.tryParse(_hrController.text);
    }
    if (_bpSysController.text.isNotEmpty) {
      vitals['systolic_bp'] = int.tryParse(_bpSysController.text);
    }
    if (_bpDiaController.text.isNotEmpty) {
      vitals['diastolic_bp'] = int.tryParse(_bpDiaController.text);
    }
    if (_spo2Controller.text.isNotEmpty) {
      vitals['spo2_pct'] = int.tryParse(_spo2Controller.text);
    }
    if (_ageController.text.isNotEmpty) {
      vitals['age'] = int.tryParse(_ageController.text);
    }
    return vitals;
  }

  /// Client-side mirror of server vitals_validator sanity bounds.
  /// These are NOT clinical thresholds — they only catch obvious typos.
  String? _validateVitals() {
    final isHindi = ref.read(isHindiProvider);
    String msg(String en, String hi) => isHindi ? hi : en;

    final tempRaw = double.tryParse(_tempController.text.trim());
    if (_tempController.text.trim().isNotEmpty && tempRaw == null) {
      return msg('Please enter a valid temperature.', 'कृपया मान्य तापमान दर्ज करें।');
    }
    if (tempRaw != null) {
      final tempF = _tempUnit == 'C' ? ((tempRaw * 9) / 5) + 32 : tempRaw;
      if (tempF < 80 || tempF > 115) {
        return msg(
          'Temperature looks invalid (plausible range 80–115°F).',
          'तापमान अमान्य लगता है (80–115°F)।',
        );
      }
    }

    final hr = int.tryParse(_hrController.text.trim());
    if (_hrController.text.trim().isNotEmpty && hr == null) {
      return msg('Please enter a valid heart rate.', 'कृपया मान्य हृदय गति दर्ज करें।');
    }
    if (hr != null && (hr < 20 || hr > 250)) {
      return msg(
        'Heart rate looks invalid (plausible range 20–250 bpm).',
        'हृदय गति अमान्य लगती है (20–250 bpm)।',
      );
    }

    final sysText = _bpSysController.text.trim();
    final diaText = _bpDiaController.text.trim();
    if (sysText.isNotEmpty || diaText.isNotEmpty) {
      final sys = int.tryParse(sysText);
      final dia = int.tryParse(diaText);
      if (sys == null || dia == null) {
        return msg(
          'Blood pressure needs both systolic and diastolic numbers.',
          'रक्तचाप के लिए ऊपरी और निचली दोनों संख्याएँ आवश्यक हैं।',
        );
      }
      if (sys < 50 || sys > 250 || dia < 20 || dia > 150) {
        return msg(
          'Blood pressure looks invalid (systolic 50–250, diastolic 20–150).',
          'रक्तचाप अमान्य लगता है (सिस्टोलिक 50–250, डायस्टोलिक 20–150)।',
        );
      }
      if (sys <= dia) {
        return msg(
          'Systolic pressure must be higher than diastolic.',
          'ऊपरी रक्तचाप निचले से अधिक होना चाहिए।',
        );
      }
    }

    final spo2 = int.tryParse(_spo2Controller.text.trim());
    if (_spo2Controller.text.trim().isNotEmpty && spo2 == null) {
      return msg('Please enter a valid SpO₂ value.', 'कृपया मान्य SpO₂ दर्ज करें।');
    }
    if (spo2 != null && (spo2 < 50 || spo2 > 100)) {
      return msg(
        'SpO₂ looks invalid (plausible range 50–100%).',
        'SpO₂ अमान्य लगता है (50–100%)।',
      );
    }

    final age = int.tryParse(_ageController.text.trim());
    if (_ageController.text.trim().isNotEmpty && (age == null || age < 0 || age > 120)) {
      return msg('Please enter a valid age (0–120).', 'कृपया मान्य आयु दर्ज करें (0–120)।');
    }

    return null;
  }

  Future<void> _submitWithVitals() async {
    if (_formKey.currentState?.validate() == false) return;
    final validationError = _validateVitals();
    if (validationError != null) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(validationError),
          backgroundColor: AppColors.emergencyRed,
        ),
      );
      return;
    }
    await _executeAssessment(_buildVitals());
  }

  Future<void> _skipVitals() async {
    await _executeAssessment(null);
  }

  Future<void> _executeAssessment(Map<String, dynamic>? vitals) async {
    if (widget.rawText.trim().isEmpty) {
      final isHindi = ref.read(isHindiProvider);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(isHindi ? 'कृपया पहले अपने लक्षण बताएं।' : 'Please describe your symptoms first.')));
      context.go(Routes.symptomText);
      return;
    }
    setState(() => _isLoading = true);
    try {
      final result = await ref.read(assessmentServiceProvider).submitAssessment(
            rawText: widget.rawText,
            inputMode: widget.inputMode,
            vitals: (vitals != null && vitals.isNotEmpty) ? vitals : null,
            durationText: _durationController.text.trim().isEmpty
                ? null
                : _durationController.text.trim(),
          );
      if (!mounted) return;
      // `assessment_id` doubles as the linked symptom_report_id, so the next
      // consultation can attach this AI read to the doctor's queue.
      ref.read(authProvider.notifier).setLastSymptomReportId(result.assessmentId);
      if (result.isEmergency) {
        context.push(Routes.emergency, extra: result);
      } else {
        context.push(
          Routes.assessment.replaceAll(':id', result.assessmentId),
          extra: result,
        );
      }
    } catch (e) {
      if (!mounted) return;
      final raw = e.toString();
      final isHindi = ref.read(isHindiProvider);
      final message = raw.contains('400')
          ? (isHindi
              ? 'कृपया दर्ज किए गए माप जाँचें और पुनः प्रयास करें।'
              : 'Please check the vitals you entered and try again.')
          : raw.contains('401')
              ? (isHindi
                  ? 'सत्र समाप्त हो गया। कृपया दोबारा लॉगिन करें।'
                  : 'Session expired. Please log in again.')
              : raw.contains('503')
                  ? (isHindi
                      ? 'मूल्यांकन सहेजा नहीं जा सका। कृपया पुनः प्रयास करें।'
                      : 'The assessment could not be saved. Please try again.')
                  : (isHindi
                      ? 'सर्वर से संपर्क नहीं हो सका। कृपया पुनः प्रयास करें।'
                      : 'Could not reach the server. Please try again.');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(message),
          backgroundColor: AppColors.emergencyRed,
        ),
      );
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isHindi = ref.watch(isHindiProvider);

    return Scaffold(
      backgroundColor: const Color(0xFFE7FEFC),
      appBar: StitchHeader(
        subtitle: isHindi ? 'माप दर्ज' : 'Vitals Intake',
        showBack: true,
        onBackTap: () {
          if (context.canPop()) {
            context.pop();
          } else {
            context.go(Routes.patientHome);
          }
        },
      ),
      body: SafeArea(
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 4-Stage Progress Stepper
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: IntakeStepper(activeStep: 2),
                ),

                // Friendly Institutional Header Banner
                _buildInstitutionalBanner(isHindi),

                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // 1. Body Temperature Card
                      _buildTemperatureCard(isHindi),
                      const SizedBox(height: 14),

                      // 2. Blood Pressure Card
                      _buildBloodPressureCard(isHindi),
                      const SizedBox(height: 14),

                      // 3. Pulse / Heart Rate Card
                      _buildPulseCard(isHindi),
                      const SizedBox(height: 14),

                      // 4. Oxygen Saturation (SpO2) Card
                      _buildSpo2Card(isHindi),
                      const SizedBox(height: 14),

                      // 5. Age & Symptom Duration (optional context for the AI)
                      _buildContextCard(isHindi),
                      const SizedBox(height: 14),

                      // Quick Context Card
                      _buildClinicalAssuranceCard(isHindi),
                      const SizedBox(height: 18),

                      // Bottom Actions Stack
                      _buildActionButtons(isHindi),
                      const SizedBox(height: 32),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ── Friendly Institutional Header Banner ──────────────────────────────────
  Widget _buildInstitutionalBanner(bool isHindi) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFDDE7E4)),
        boxShadow: const [
          BoxShadow(color: Color(0x06000000), blurRadius: 6, offset: Offset(0, 2)),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: const BoxDecoration(
              color: Color(0xFFDCF2F0),
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.info_rounded, color: AppColors.primary, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isHindi ? 'स्वास्थ्य माप' : 'Vital Signs',
                  style: const TextStyle(
                    fontFamily: 'NotoSans',
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF0A1F1E),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  isHindi
                      ? 'सभी माप वैकल्पिक हैं। आप इन्हें छोड़ सकते हैं और सीधे आगे बढ़ सकते हैं।'
                      : 'All vitals are optional. You can enter what you know or skip entirely.',
                  style: const TextStyle(
                    fontFamily: 'NotoSans',
                    fontSize: 12,
                    color: Color(0xFF3E4943),
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── 1. Body Temperature Card ──────────────────────────────────────────────
  Widget _buildTemperatureCard(bool isHindi) {
    double? val = double.tryParse(_tempController.text);
    bool isElevated = false;
    bool isLowTemp = false;
    if (val != null) {
      final valF = _tempUnit == 'C' ? ((val * 9) / 5) + 32 : val;
      if (valF > 99.5) isElevated = true;
      if (valF < 97.0) isLowTemp = true;
    }

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFDDE7E4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  const Icon(Icons.device_thermostat_rounded, color: AppColors.primary, size: 22),
                  const SizedBox(width: 8),
                  Text(
                    isHindi ? 'शरीर का तापमान' : 'Body Temperature',
                    style: const TextStyle(
                      fontFamily: 'NotoSans',
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF0A1F1E),
                    ),
                  ),
                ],
              ),
              // Unit Toggle Pill
              Container(
                decoration: BoxDecoration(
                  color: const Color(0xFFDCF2F0),
                  borderRadius: BorderRadius.circular(20),
                ),
                padding: const EdgeInsets.all(2),
                child: Row(
                  children: [
                    _buildUnitOption('°F', _tempUnit == 'F', () => _toggleTempUnit('F')),
                    _buildUnitOption('°C', _tempUnit == 'C', () => _toggleTempUnit('C')),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Stepper Row
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              IconButton(
                onPressed: () => _adjustTemp(-0.2),
                icon: const Icon(Icons.remove_rounded),
                style: IconButton.styleFrom(
                  backgroundColor: const Color(0xFFDCF2F0),
                  foregroundColor: const Color(0xFF0A1F1E),
                ),
              ),
              Column(
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      SizedBox(
                        width: 115,
                        child: TextField(
                          controller: _tempController,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontFamily: 'NotoSans',
                            fontSize: 28,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFF0A1F1E),
                          ),
                          decoration: const InputDecoration(
                            hintText: '--',
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            filled: false,
                            contentPadding: EdgeInsets.zero,
                            isDense: true,
                          ),
                          onChanged: (_) => setState(() {}),
                        ),
                      ),
                      Text(
                        '°$_tempUnit',
                        style: const TextStyle(
                          fontFamily: 'NotoSans',
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF6E7A73),
                        ),
                      ),
                    ],
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: (isElevated || isLowTemp) ? const Color(0xFFFFDAD6) : const Color(0xFFDCF2F0),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      val == null
                          ? (isHindi ? 'दर्ज नहीं' : 'Not entered')
                          : isElevated
                              ? (isHindi ? 'हल्का बढ़ा हुआ' : 'Slightly elevated')
                          : isLowTemp
                              ? (isHindi ? 'सामान्य से कम' : 'Below usual range')
                              : (isHindi
                                  ? 'सामान्य (${_tempUnit == 'F' ? '97.0 - 99.0 °F' : '36.1 - 37.2 °C'})'
                                  : 'Normal (${_tempUnit == 'F' ? '97.0 - 99.0 °F' : '36.1 - 37.2 °C'})'),
                      style: TextStyle(
                        fontFamily: 'NotoSans',
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: val == null
                            ? AppColors.onSurfaceVariant
                            : (isElevated || isLowTemp)
                                ? const Color(0xFF93000A)
                                : AppColors.primary,
                      ),
                    ),
                  ),
                ],
              ),
              IconButton(
                onPressed: () => _adjustTemp(0.2),
                icon: const Icon(Icons.add_rounded),
                style: IconButton.styleFrom(
                  backgroundColor: const Color(0xFFDCF2F0),
                  foregroundColor: const Color(0xFF0A1F1E),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),

          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: () => setState(() => _tempController.clear()),
              child: Text(
                isHindi ? 'मुझे नहीं पता' : "I don't know",
                style: const TextStyle(fontFamily: 'NotoSans', fontSize: 11, color: AppColors.secondary),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ── 2. Blood Pressure Card ────────────────────────────────────────────────
  Widget _buildBloodPressureCard(bool isHindi) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFDDE7E4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  const Icon(Icons.monitor_heart_rounded, color: AppColors.primary, size: 22),
                  const SizedBox(width: 8),
                  Text(
                    isHindi ? 'रक्तचाप' : 'Blood Pressure',
                    style: const TextStyle(
                      fontFamily: 'NotoSans',
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF0A1F1E),
                    ),
                  ),
                ],
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFFDCF2F0),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: const Text(
                  'mmHg',
                  style: TextStyle(fontFamily: 'NotoSans', fontSize: 11, color: Color(0xFF3E4943)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          Row(
            children: [
              Expanded(
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFE1F8F6),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        isHindi ? 'ऊपरी (सिस्टोलिक)' : 'Systolic',
                        style: const TextStyle(fontFamily: 'NotoSans', fontSize: 11, color: Color(0xFF3E4943)),
                      ),
                      TextField(
                        controller: _bpSysController,
                        keyboardType: TextInputType.number,
                        style: const TextStyle(
                          fontFamily: 'NotoSans',
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                          color: Color(0xFF0A1F1E),
                        ),
                        decoration: const InputDecoration(
                          hintText: 'e.g. 120',
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          filled: false,
                          contentPadding: EdgeInsets.symmetric(vertical: 4),
                          isDense: true,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFE1F8F6),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        isHindi ? 'निचला (डायस्टोलिक)' : 'Diastolic',
                        style: const TextStyle(fontFamily: 'NotoSans', fontSize: 11, color: Color(0xFF3E4943)),
                      ),
                      TextField(
                        controller: _bpDiaController,
                        keyboardType: TextInputType.number,
                        style: const TextStyle(
                          fontFamily: 'NotoSans',
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                          color: Color(0xFF0A1F1E),
                        ),
                        decoration: const InputDecoration(
                          hintText: 'e.g. 80',
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          filled: false,
                          contentPadding: EdgeInsets.symmetric(vertical: 4),
                          isDense: true,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),

          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFFDCF2F0),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  (_bpSysController.text.trim().isEmpty && _bpDiaController.text.trim().isEmpty) ? (isHindi ? 'दर्ज नहीं' : 'Not entered') : (isHindi ? 'दर्ज मूल्य' : 'Entered value'),
                  style: const TextStyle(
                    fontFamily: 'NotoSans',
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    color: AppColors.primary,
                  ),
                ),
              ),
              TextButton(
                onPressed: () => setState(() {
                  _bpSysController.clear();
                  _bpDiaController.clear();
                }),
                child: Text(
                  isHindi ? 'मुझे नहीं पता' : "I don't know",
                  style: const TextStyle(fontFamily: 'NotoSans', fontSize: 11, color: AppColors.secondary),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ── 3. Pulse / Heart Rate Card ────────────────────────────────────────────
  Widget _buildPulseCard(bool isHindi) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFDDE7E4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  const Icon(Icons.favorite_rounded, color: AppColors.primary, size: 22),
                  const SizedBox(width: 8),
                  Text(
                    isHindi ? 'नाड़ी की गति' : 'Heart Rate',
                    style: const TextStyle(
                      fontFamily: 'NotoSans',
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF0A1F1E),
                    ),
                  ),
                ],
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFFDCF2F0),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: const Text(
                  'bpm',
                  style: TextStyle(fontFamily: 'NotoSans', fontSize: 11, color: Color(0xFF3E4943)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              IconButton(
                onPressed: () => _adjustPulse(-1),
                icon: const Icon(Icons.remove_rounded),
                style: IconButton.styleFrom(
                  backgroundColor: const Color(0xFFDCF2F0),
                  foregroundColor: const Color(0xFF0A1F1E),
                ),
              ),
              Column(
                children: [
                  SizedBox(
                    width: 95,
                    child: TextField(
                      controller: _hrController,
                      keyboardType: TextInputType.number,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontFamily: 'NotoSans',
                        fontSize: 28,
                        fontWeight: FontWeight.w800,
                        color: Color(0xFF0A1F1E),
                      ),
                      decoration: const InputDecoration(
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        filled: false,
                        contentPadding: EdgeInsets.zero,
                        isDense: true,
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: const Color(0xFFDCF2F0),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      (int.tryParse(_hrController.text.trim()) == null ? (isHindi ? 'दर्ज नहीं' : 'Not entered') : ((int.tryParse(_hrController.text.trim())! >= 60 && int.tryParse(_hrController.text.trim())! <= 100) ? (isHindi ? 'सामान्य सीमा में' : 'Within typical range') : (isHindi ? 'सामान्य सीमा से बाहर' : 'Outside typical range'))),
                      style: const TextStyle(
                        fontFamily: 'NotoSans',
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: AppColors.primary,
                      ),
                    ),
                  ),
                ],
              ),
              IconButton(
                onPressed: () => _adjustPulse(1),
                icon: const Icon(Icons.add_rounded),
                style: IconButton.styleFrom(
                  backgroundColor: const Color(0xFFDCF2F0),
                  foregroundColor: const Color(0xFF0A1F1E),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),

          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: () => setState(() => _hrController.clear()),
              child: Text(
                isHindi ? 'मुझे नहीं पता' : "I don't know",
                style: const TextStyle(fontFamily: 'NotoSans', fontSize: 11, color: AppColors.secondary),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ── 4. Oxygen Saturation (SpO2) Card ──────────────────────────────────────
  Widget _buildSpo2Card(bool isHindi) {
    int? val = int.tryParse(_spo2Controller.text);
    bool isLow = val != null && val < 95;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFDDE7E4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  const Icon(Icons.air_rounded, color: AppColors.primary, size: 22),
                  const SizedBox(width: 8),
                  Text(
                    isHindi ? 'ऑक्सीजन स्तर (SpO2)' : 'Oxygen Level (SpO2)',
                    style: const TextStyle(
                      fontFamily: 'NotoSans',
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF0A1F1E),
                    ),
                  ),
                ],
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFFDCF2F0),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: const Text(
                  '%',
                  style: TextStyle(fontFamily: 'NotoSans', fontSize: 11, color: Color(0xFF3E4943)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              IconButton(
                onPressed: () => _adjustSpo2(-1),
                icon: const Icon(Icons.remove_rounded),
                style: IconButton.styleFrom(
                  backgroundColor: const Color(0xFFDCF2F0),
                  foregroundColor: const Color(0xFF0A1F1E),
                ),
              ),
              Column(
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 85,
                        child: TextField(
                          controller: _spo2Controller,
                          keyboardType: TextInputType.number,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontFamily: 'NotoSans',
                            fontSize: 28,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFF0A1F1E),
                          ),
                          decoration: const InputDecoration(
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            filled: false,
                            contentPadding: EdgeInsets.zero,
                            isDense: true,
                          ),
                          onChanged: (_) => setState(() {}),
                        ),
                      ),
                      const Text(
                        '%',
                        style: TextStyle(
                          fontFamily: 'NotoSans',
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF6E7A73),
                        ),
                      ),
                    ],
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: isLow ? const Color(0xFFFFDAD6) : const Color(0xFFDCF2F0),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      val == null
                          ? (isHindi ? 'दर्ज नहीं' : 'Not entered')
                          : isLow
                              ? (isHindi ? 'सतर्कता (<95%)' : 'Low (<95%)')
                              : (isHindi ? 'सुरक्षित (95% - 100%)' : 'Safe (95% - 100%)'),
                      style: TextStyle(
                        fontFamily: 'NotoSans',
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: val == null
                            ? AppColors.onSurfaceVariant
                            : isLow
                                ? const Color(0xFF93000A)
                                : AppColors.primary,
                      ),
                    ),
                  ),
                ],
              ),
              IconButton(
                onPressed: () => _adjustSpo2(1),
                icon: const Icon(Icons.add_rounded),
                style: IconButton.styleFrom(
                  backgroundColor: const Color(0xFFDCF2F0),
                  foregroundColor: const Color(0xFF0A1F1E),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),

          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: () => setState(() => _spo2Controller.clear()),
              child: Text(
                isHindi ? 'मुझे नहीं पता' : "I don't know",
                style: const TextStyle(fontFamily: 'NotoSans', fontSize: 11, color: AppColors.secondary),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ── 5. Age & Symptom Duration (optional context for the AI) ───────────────
  Widget _buildContextCard(bool isHindi) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFDDE7E4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.person_outline_rounded, color: AppColors.primary, size: 22),
              const SizedBox(width: 8),
              Text(
                isHindi ? 'अतिरिक्त जानकारी (वैकल्पिक)' : 'Additional Context (optional)',
                style: const TextStyle(
                  fontFamily: 'NotoSans',
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF0A1F1E),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _ageController,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: InputDecoration(
                    labelText: isHindi ? 'आयु (वर्ष)' : 'Age (years)',
                    hintText: '42',
                    filled: false,
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 2,
                child: TextField(
                  controller: _durationController,
                  decoration: InputDecoration(
                    labelText: isHindi ? 'लक्षण कब से?' : 'Symptom duration',
                    hintText: isHindi ? 'जैसे: 2 दिन' : 'e.g. 2 days',
                    filled: false,
                    isDense: true,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ── Quick Clinical Assurance Card ─────────────────────────────────────────
  Widget _buildClinicalAssuranceCard(bool isHindi) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFDCF2F0),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: const BoxDecoration(
              color: Colors.white,
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.healing_rounded, color: AppColors.primary, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isHindi ? 'सटीक सलाह के लिए' : 'For accurate guidance',
                  style: const TextStyle(
                    fontFamily: 'NotoSans',
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF0A1F1E),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  isHindi
                      ? 'यदि कोई उपकरण पास नहीं है, तो सीधे छोड़ सकते हैं। हमारा AI डॉक्टर लक्षणों के आधार पर भी परामर्श देगा।'
                      : 'If you do not have medical devices nearby, you can skip. The AI will evaluate based on your reported symptoms.',
                  style: const TextStyle(
                    fontFamily: 'NotoSans',
                    fontSize: 11,
                    color: Color(0xFF3E4943),
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── Bottom Action Deck ────────────────────────────────────────────────────
  Widget _buildActionButtons(bool isHindi) {
    return Column(
      children: [
        ElevatedButton.icon(
          onPressed: _isLoading ? null : _submitWithVitals,
          icon: _isLoading
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                )
              : const Icon(Icons.verified_rounded, size: 20),
          label: Text(
            isHindi ? 'माप सहेजें और मूल्यांकन देखें' : 'Save Vitals & Assess Urgency',
            style: const TextStyle(
              fontFamily: 'NotoSans',
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.primary,
            foregroundColor: Colors.white,
            minimumSize: const Size.fromHeight(52),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            elevation: 4,
          ),
        ),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          onPressed: _isLoading ? null : _skipVitals,
          icon: const Icon(Icons.skip_next_rounded, size: 20, color: AppColors.secondary),
          label: Text(
            isHindi ? 'अभी छोड़ें और मूल्यांकन देखें' : 'Skip Vitals & Assess Urgency',
            style: const TextStyle(
              fontFamily: 'NotoSans',
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: AppColors.secondary,
            ),
          ),
          style: OutlinedButton.styleFrom(
            backgroundColor: Colors.white,
            minimumSize: const Size.fromHeight(48),
            side: const BorderSide(color: Color(0xFFBDC9C1)),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          ),
        ),
      ],
    );
  }

  Widget _buildUnitOption(String label, bool isSelected, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: isSelected ? Colors.white : Colors.transparent,
          borderRadius: BorderRadius.circular(16),
          boxShadow: isSelected
              ? const [BoxShadow(color: Color(0x10000000), blurRadius: 4)]
              : null,
        ),
        child: Text(
          label,
          style: TextStyle(
            fontFamily: 'NotoSans',
            fontSize: 11,
            fontWeight: FontWeight.w800,
            color: isSelected ? AppColors.primary : const Color(0xFF6E7A73),
          ),
        ),
      ),
    );
  }
}
