// AarogyaMP — Doctor Directory Service (M2 — Person C)
// Live: GET /api/doctors?specialty=&lat=&lng=&radius_km=
// Mirrors DoctorOut schema (FROZEN §11). Server-side: only verified doctors returned.

import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../api/api_client.dart';
import '../api/endpoints.dart';
import '../models/doctor_model.dart';

class DoctorService {
  final Dio _dio;
  DoctorService(this._dio);

  /// Fetch verified doctors. All params optional.
  /// Server enforces verification_status == 'verified' — no client-side filtering needed.
  Future<List<Doctor>> getDoctors({
    String? specialty,
    double? lat,
    double? lng,
    double? radiusKm,
  }) async {
    final params = <String, dynamic>{};
    if (specialty != null) params['specialty'] = specialty;
    if (lat != null) params['lat'] = lat;
    if (lng != null) params['lng'] = lng;
    if (radiusKm != null && lat != null && lng != null) params['radius_km'] = radiusKm;
    params['limit'] = 500;

    final response = await _dio.get(
      Endpoints.listDoctors,
      queryParameters: params.isEmpty ? null : params,
    );
    final raw = response.data;
    final Map<String, dynamic> data;
    if (raw is String) {
      data = json.decode(raw) as Map<String, dynamic>;
    } else if (raw is Map) {
      data = Map<String, dynamic>.from(raw);
    } else {
      data = <String, dynamic>{};
    }
    final doctorsList = (data['doctors'] as List?) ?? [];
    return doctorsList.map((d) {
      if (d is Map) {
        return Doctor.fromJson(Map<String, dynamic>.from(d));
      }
      return Doctor.fromJson(d as Map<String, dynamic>);
    }).toList();
  }

  /// Fetch a single verified doctor by ID (GET /api/doctors/{id}).
  /// Returns null on 404 (unverified or missing) so the UI can show a clean
  /// "profile unavailable" state.
  Future<Doctor?> getDoctorById(String id) async {
    try {
      final response = await _dio.get(Endpoints.getDoctor(id));
      final raw = response.data;
      if (raw is Map) {
        return Doctor.fromJson(Map<String, dynamic>.from(raw));
      }
      return null;
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) return null;
      rethrow;
    }
  }
}

final doctorServiceProvider = Provider<DoctorService>((ref) {
  return DoctorService(ref.watch(dioProvider));
});
