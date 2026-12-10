// AarogyaMP — Consultation / Queue models (M2 — Person C)
// Mirrors PatientQueueItem schema (FROZEN §11 — schemas.py).

import 'package:intl/intl.dart';
import 'assessment_model.dart';

/// The backend stores timestamps as naive UTC (`datetime.utcnow()`).
/// `DateTime.parse` would treat a missing offset as local time, shifting
/// displayed times and reconnect/queue calculations. Treat offset-less values
/// as UTC; values with an explicit offset are honored as-is.
DateTime parseServerTimestamp(String value) {
  final parsed = DateTime.parse(value);
  final hasOffset = value.endsWith('Z') || RegExp(r'[+-]\d{2}:?\d{2}$').hasMatch(value.trim());
  if (hasOffset) return parsed.toUtc();
  if (parsed.isUtc) return parsed;
  return DateTime.utc(parsed.year, parsed.month, parsed.day, parsed.hour, parsed.minute, parsed.second, parsed.millisecond, parsed.microsecond);
}

class QueueVitals {
  final double? temperatureF;
  final int? heartRateBpm;
  final int? systolicBp;
  final int? diastolicBp;
  final int? spo2Pct;

  const QueueVitals({
    this.temperatureF,
    this.heartRateBpm,
    this.systolicBp,
    this.diastolicBp,
    this.spo2Pct,
  });

  factory QueueVitals.fromJson(Map<String, dynamic> json) => QueueVitals(
        temperatureF: (json['temperature_f'] as num?)?.toDouble(),
        heartRateBpm: json['heart_rate_bpm'] as int?,
        systolicBp: json['systolic_bp'] as int?,
        diastolicBp: json['diastolic_bp'] as int?,
        spo2Pct: json['spo2_pct'] as int?,
      );

  String get summaryText {
    final parts = <String>[];
    if (temperatureF != null) parts.add('Temp: ${temperatureF!.toStringAsFixed(1)}°F');
    if (heartRateBpm != null) parts.add('HR: $heartRateBpm bpm');
    if (systolicBp != null && diastolicBp != null) {
      parts.add('BP: $systolicBp/$diastolicBp mmHg');
    }
    if (spo2Pct != null) parts.add('SpO₂: $spo2Pct%');
    return parts.join(' · ');
  }
}

class PatientQueueItem {
  final String consultationId;
  final String patientName;
  final String symptomSummary;
  final String? riskLevel; // "LOW" | "MODERATE" | "HIGH" | "EMERGENCY" | null
  final bool isEmergency;
  final DateTime startedAt;
  final QueueVitals? vitals;
  final String? assessmentId;
  final String? symptomReportId;
  final List<PossibleCondition>? possibleConditions;
  final String? recommendedSpecialty;
  final String? recommendationText;
  final String? aiStatus;

  const PatientQueueItem({
    required this.consultationId,
    required this.patientName,
    required this.symptomSummary,
    this.riskLevel,
    required this.isEmergency,
    required this.startedAt,
    this.vitals,
    this.assessmentId,
    this.symptomReportId,
    this.possibleConditions,
    this.recommendedSpecialty,
    this.recommendationText,
    this.aiStatus,
  });

  factory PatientQueueItem.fromJson(Map<String, dynamic> json) =>
      PatientQueueItem(
        consultationId: json['consultation_id'] as String,
        patientName: json['patient_name'] as String,
        symptomSummary: json['symptom_summary'] as String,
        riskLevel: json['risk_level'] as String?,
        isEmergency: json['is_emergency'] as bool? ?? false,
        startedAt: parseServerTimestamp(json['started_at'] as String),
        vitals: json['vitals'] != null
            ? QueueVitals.fromJson(json['vitals'] as Map<String, dynamic>)
            : null,
        assessmentId: json['assessment_id'] as String?,
        symptomReportId: json['symptom_report_id'] as String?,
        possibleConditions: (json['possible_conditions'] as List?)
            ?.map((e) => PossibleCondition.fromJson(
                  Map<String, dynamic>.from(e as Map),
                ))
            .toList(),
        recommendedSpecialty: json['recommended_specialty'] as String?,
        recommendationText: json['recommendation_text'] as String?,
        aiStatus: json['ai_status'] as String?,
      );

  /// Human-readable "X min ago" / "X hrs ago" label.
  String get timeAgoText {
    final diff = DateTime.now().toUtc().difference(startedAt.toUtc());
    if (diff.isNegative) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes} min ago';
    if (diff.inHours < 24) return '${diff.inHours} hrs ago';
    return DateFormat('d MMM').format(startedAt.toLocal());
  }

  String get displayRiskLevel => riskLevel ?? 'UNKNOWN';
}

/// One row in the server-side consultation history (both roles).
class ConsultationSummary {
  final String consultationId;
  final String role; // patient | doctor
  final String? peerId;
  final String peerName;
  final String? peerSpecialty;
  final bool peerVerified;
  final String channel;
  final String status;
  final DateTime startedAt;
  final DateTime? endedAt;
  final String? symptomReportId;
  final String? riskLevel;

  const ConsultationSummary({
    required this.consultationId,
    required this.role,
    this.peerId,
    required this.peerName,
    this.peerSpecialty,
    this.peerVerified = false,
    required this.channel,
    required this.status,
    required this.startedAt,
    this.endedAt,
    this.symptomReportId,
    this.riskLevel,
  });

  factory ConsultationSummary.fromJson(Map<String, dynamic> json) =>
      ConsultationSummary(
        consultationId: json['consultation_id'] as String,
        role: json['role'] as String,
        peerId: json['peer_id'] as String?,
        peerName: json['peer_name'] as String,
        peerSpecialty: json['peer_specialty'] as String?,
        peerVerified: json['peer_verified'] as bool? ?? false,
        channel: json['channel'] as String,
        status: json['status'] as String,
        startedAt: parseServerTimestamp(json['started_at'] as String),
        endedAt: json['ended_at'] != null
            ? parseServerTimestamp(json['ended_at'] as String)
            : null,
        symptomReportId: json['symptom_report_id'] as String?,
        riskLevel: json['risk_level'] as String?,
      );

  /// Adapter for the existing history card widget.
  Map<String, dynamic> toLegacyMap() => {
        'consultationId': consultationId,
        'doctorId': peerId,
        'doctorName': peerName,
        'specialty': role == 'doctor' ? 'Patient consultation' : (peerSpecialty ?? ''),
        'peerVerified': peerVerified,
        'updatedAt': (endedAt ?? startedAt).toLocal().toIso8601String(),
        'status': status,
        'riskLevel': riskLevel,
        'isDoctor': role == 'patient',
      };
}

