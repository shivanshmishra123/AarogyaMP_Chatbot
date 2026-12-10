// AarogyaMP — Consultation + Chat Message Service (M2 — Person C)
// Wraps:
//   POST /api/consultations          → create consultation, returns consultation_id
//   GET  /api/consultations/{id}/messages  → paginated chat history (for load + reconnect)

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import '../api/api_client.dart';
import '../models/consultation_model.dart';
import '../api/endpoints.dart';
import '../providers/auth_provider.dart';

/// Mirrors ChatMessageOut schema (FROZEN §11).
class ChatMessageModel {
  final String id;
  final String consultationId;
  final String senderRole; // "patient" | "doctor"
  final String messageType; // "text" | "voice" | "image" | "document"
  final String? text;
  final String? filePath;
  final DateTime timestamp;

  const ChatMessageModel({
    required this.id,
    required this.consultationId,
    required this.senderRole,
    required this.messageType,
    this.text,
    this.filePath,
    required this.timestamp,
  });

  bool get isPatient => senderRole == 'patient';

  factory ChatMessageModel.fromJson(Map<String, dynamic> json) =>
      ChatMessageModel(
        id: json['id'] as String,
        consultationId: json['consultation_id'] as String,
        senderRole: json['sender_role'] as String,
        messageType: json['message_type'] as String,
        text: json['text'] as String?,
        filePath: json['file_path'] as String?,
        timestamp: parseServerTimestamp(json['timestamp'] as String),
      );

  /// Used to reconstruct from a WebSocket broadcast payload (same shape).
  factory ChatMessageModel.fromWsBroadcast(Map<String, dynamic> json) =>
      ChatMessageModel.fromJson(json);

  Map<String, dynamic> toJson() => {
        'id': id,
        'consultation_id': consultationId,
        'sender_role': senderRole,
        'message_type': messageType,
        'text': text,
        'file_path': filePath,
        'timestamp': timestamp.toUtc().toIso8601String(),
      };
}

/// Response from `POST /api/consultations/{id}/attachments`.
class AttachmentUpload {
  final String filePath;
  final String fileName;
  final String messageType;
  final String? contentType;
  final int? sizeBytes;

  const AttachmentUpload({
    required this.filePath,
    required this.fileName,
    required this.messageType,
    this.contentType,
    this.sizeBytes,
  });

  factory AttachmentUpload.fromJson(Map<String, dynamic> json) =>
      AttachmentUpload(
        filePath: json['file_path'] as String,
        fileName: json['file_name'] as String,
        messageType: json['message_type'] as String,
        contentType: json['content_type'] as String?,
        sizeBytes: json['size_bytes'] as int?,
      );
}

class ConsultationService {
  final Dio _dio;
  ConsultationService(this._dio);
  /// POST /api/consultations — creates a chat consultation, returns consultation_id.
  Future<String> createConsultation({
    required String doctorId,
    String? symptomReportId,
  }) async {
    final response = await _dio.post(
      Endpoints.createConsultation,
      data: {
        'doctor_id': doctorId,
        'channel': 'chat',
        if (symptomReportId != null) 'symptom_report_id': symptomReportId,
      },
    );
    return response.data['consultation_id'] as String;
  }

  /// GET /api/consultations/{id}/messages — returns chronological message list.
  /// Used on initial load AND on reconnect to catch up on missed messages.
  Future<List<ChatMessageModel>> getMessages(
    String consultationId, {
    int limit = 50,
    String? before,
    DateTime? since,
  }) async {
    final response = await _dio.get(
      Endpoints.getMessages(consultationId),
      queryParameters: {
        'limit': limit,
        if (before != null) 'before': before,
        if (since != null) 'since': since.toUtc().toIso8601String(),
      },
    );
    return (response.data['messages'] as List)
        .map((m) => ChatMessageModel.fromJson(m as Map<String, dynamic>))
        .toList();
  }

  /// POST /api/consultations/{id}/close — doctor marks the thread resolved.
  Future<void> closeConsultation(String consultationId) async {
    await _dio.post(Endpoints.closeConsultation(consultationId));
  }

  /// Upload an image / voice note / document to a consultation.
  Future<AttachmentUpload> uploadAttachment({
    required String consultationId,
    required String localPath,
    required String fileName,
  }) async {
    final form = FormData.fromMap({
      'file': await MultipartFile.fromFile(localPath, filename: fileName),
    });
    final response = await _dio.post(
      Endpoints.attachments(consultationId),
      data: form,
    );
    return AttachmentUpload.fromJson(
      Map<String, dynamic>.from(response.data as Map),
    );
  }

  /// Download an attachment to a temporary file and return its local path.
  Future<String> downloadAttachment({
    required String consultationId,
    required String storedPath,
  }) async {
    final fileName = storedPath.split('/').last;
    final dir = await getTemporaryDirectory();
    final target = '${dir.path}/aarogyamp_${DateTime.now().millisecondsSinceEpoch}_$fileName';
    await _dio.download(
      Endpoints.attachment(consultationId, fileName),
      target,
    );
    return target;
  }

  /// GET /api/consultations — server-side history for the current role.
  Future<List<ConsultationSummary>> getHistory({int limit = 500}) async {
    final response = await _dio.get(Endpoints.listConsultations, queryParameters: {'limit': limit});
    final list = (response.data['consultations'] as List?) ?? [];
    return list
        .map((e) => ConsultationSummary.fromJson(
              Map<String, dynamic>.from(e as Map),
            ))
        .toList();
  }
}

final consultationServiceProvider = Provider<ConsultationService>((ref) {
  return ConsultationService(ref.watch(dioProvider));
});

/// Server-side history; keyed to the signed-in user so an account switch
/// cannot surface the previous user's cached rows.
final consultationHistoryProvider =
    FutureProvider.autoDispose<List<ConsultationSummary>>((ref) {
  final userId = ref.watch(authProvider.select((s) => s.userId));
  final isAuth = ref.watch(authProvider.select((s) => s.isAuthenticated));
  if (!isAuth || userId == null) return Future.value(const <ConsultationSummary>[]);
  return ref.watch(consultationServiceProvider).getHistory();
});
