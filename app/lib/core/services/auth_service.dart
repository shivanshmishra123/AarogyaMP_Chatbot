// AarogyaMP — Auth Service (M2 — Person C)
// Wraps real HTTP login/register calls. All token persistence via SharedPreferences.
// Used only when USE_MOCKS=false. Mock path stays in AuthNotifier.
//
// JWT payload structure (set by Person A's auth.py):
//   { "sub": "<user_id>", "role": "patient"|"doctor", "exp": ..., "iat": ..., "type": "access" }
//
// Login response (AuthResponse schema — FROZEN §11):
//   { "access_token": str, "refresh_token": str, "role": str }
// The app then calls GET /api/auth/me to hydrate name, phone and doctor
// verification_status instead of assuming them client-side.

import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../api/endpoints.dart';
import '../providers/auth_provider.dart';

class _InvalidTokenException implements Exception {
  const _InvalidTokenException();
}

class AuthService {
  final Dio _dio;
  final SharedPreferences _prefs;

  // SharedPreferences keys
  static const _kAccessToken = 'auth_access_token';
  static const _kRefreshToken = 'auth_refresh_token';
  static const _kRole = 'auth_role';
  static const _kName = 'auth_name';
  static const _kPhone = 'auth_phone';
  static const _kUserId = 'auth_user_id';
  static const _kLastConsultationId = 'auth_last_consultation_id';
  static const _kLastConsultationDoctorName = 'auth_last_consultation_doctor_name';
  static const _kDoctorConsultations = 'auth_doctor_consultations_map';
  static const _kLastSymptomReportId = 'auth_last_symptom_report_id';
  static const _kDoctorVerified = 'auth_doctor_verified';

  AuthService(this._dio, this._prefs);

  /// Read stored access token (used by AuthInterceptor + WebSocket).
  String? get storedToken => _prefs.getString(_kAccessToken);

  /// Profile lookup with a short timeout so session restore never hangs for
  /// the full API timeout when the backend is unreachable.
  Future<Map<String, dynamic>?> _fetchProfile(String token) async {
    try {
      final profileDio = Dio(
        BaseOptions(
          baseUrl: _dio.options.baseUrl,
          connectTimeout: const Duration(seconds: 8),
          receiveTimeout: const Duration(seconds: 8),
          headers: {'Content-Type': 'application/json'},
        ),
      );
      final response = await profileDio.get(
        Endpoints.me,
        options: Options(headers: {'Authorization': 'Bearer $token'}),
      );
      final data = response.data;
      if (data is Map) return Map<String, dynamic>.from(data);
      return null;
    } on DioException catch (e) {
      // 401 means the token is invalid — the caller must clear the session.
      if (e.response?.statusCode == 401) {
        throw const _InvalidTokenException();
      }
      return null;
    }
  }

  Future<void> _persistProfileFlags(bool doctorVerified) async {
    await _prefs.setBool(_kDoctorVerified, doctorVerified);
  }

  static String normalizePhone(String value) {
    var digits = value.replaceAll(RegExp(r'\D'), '');
    if (digits.length == 12 && digits.startsWith('91')) digits = digits.substring(2);
    if (digits.length == 11 && digits.startsWith('0')) digits = digits.substring(1);
    return digits;
  }

  Future<void> _clearPreviousIdentity() async {
    final chatKeys = _prefs.getKeys().where((k) => k.startsWith('chat_history_')).toList();
    await Future.wait([
      _prefs.remove(_kRole),
      _prefs.remove(_kName),
      _prefs.remove(_kPhone),
      _prefs.remove(_kUserId),
      _prefs.remove(_kDoctorVerified),
      _prefs.remove(_kLastConsultationId),
      _prefs.remove(_kLastConsultationDoctorName),
      _prefs.remove(_kDoctorConsultations),
      _prefs.remove(_kLastSymptomReportId),
      for (final key in chatKeys) _prefs.remove(key),
    ]);
  }

  Future<void> revokeServerSession() async {
    final access = _prefs.getString(_kAccessToken);
    final refresh = _prefs.getString(_kRefreshToken);
    if ((access == null || access.isEmpty) && (refresh == null || refresh.isEmpty)) return;
    try {
      await _dio.post(
        Endpoints.logout,
        data: {'refresh_token': refresh},
        options: Options(headers: {
          if (access != null && access.isNotEmpty) 'Authorization': 'Bearer $access',
        }),
      );
    } catch (_) {
      // Best effort: local session is cleared regardless.
    }
  }

  /// Decode the JWT payload section without verifying the signature.
  /// Only used to extract non-sensitive claims (sub, role, exp) on the client side.
  Map<String, dynamic> _decodeJwtPayload(String token) {
    try {
      final parts = token.split('.');
      if (parts.length != 3) return {};
      // Base64url padding
      var payload = parts[1];
      payload += '=' * ((4 - payload.length % 4) % 4);
      final decoded = utf8.decode(base64Url.decode(payload));
      return jsonDecode(decoded) as Map<String, dynamic>;
    } catch (_) {
      return {};
    }
  }

  /// POST /api/auth/login — phone + password → JWT tokens.
  Future<AuthState> login({
    required String phone,
    required String password,
  }) async {
    final response = await _dio.post(
      Endpoints.login,
      data: {'phone': phone, 'password': password},
    );
    final data = response.data as Map<String, dynamic>;
    final accessToken = data['access_token'] as String;
    final refreshToken = data['refresh_token'] as String;
    final role = data['role'] as String;

    final claims = _decodeJwtPayload(accessToken);
    final userId = claims['sub'] as String? ?? '';

    await _prefs.setString(_kAccessToken, accessToken);
    await _prefs.setString(_kRefreshToken, refreshToken);
    await _prefs.setString(_kRole, role);
    await _prefs.setString(_kUserId, userId);

    // Fetch the server-side profile so the app knows the real name and
    // verification status instead of guessing. A transient profile failure
    // must not block a successful login.
    Map<String, dynamic>? profile;
    try {
      profile = await _fetchProfile(accessToken);
    } catch (_) {
      profile = null;
    }

    final resolvedRole = (profile?['role'] as String?) ?? role;
    final resolvedPhone = (profile?['phone'] as String?) ?? normalizePhone(phone);
    await _clearPreviousIdentity();
    final resolvedName = profile?['name'] as String?;
    final isVerified = resolvedRole == 'doctor'
        ? (profile?['verification_status'] == 'verified')
        : true;
    final verificationStatus = resolvedRole == 'doctor'
        ? (profile?['verification_status'] as String?)
        : null;

    if (resolvedName != null) await _prefs.setString(_kName, resolvedName);
    await _prefs.setString(_kPhone, resolvedPhone);
    await _prefs.setString(_kRole, resolvedRole);
    await _persistProfileFlags(isVerified);

    return AuthState(
      isAuthenticated: true,
      role: resolvedRole == 'doctor' ? UserRole.doctor : UserRole.patient,
      userId: userId,
      name: resolvedName,
      phone: resolvedPhone,
      accessToken: accessToken,
      isDoctorVerified: isVerified,
      verificationStatus: verificationStatus,
      lastSymptomReportId: _prefs.getString(_kLastSymptomReportId),
    );
  }

  /// POST /api/auth/register — full registration payload.
  Future<AuthState> register({
    required String name,
    required String phone,
    required String password,
    required UserRole role,
    String? specialty,    // required for doctors (server validates)
    String? qualification,
  }) async {
    final response = await _dio.post(
      Endpoints.register,
      data: {
        'name': name,
        'phone': phone,
        'password': password,
        'role': role == UserRole.doctor ? 'doctor' : 'patient',
        if (specialty != null) 'specialty': specialty,
        if (qualification != null && qualification.isNotEmpty)
          'qualification': qualification,
      },
    );
    final data = response.data as Map<String, dynamic>;
    final accessToken = data['access_token'] as String;
    final refreshToken = data['refresh_token'] as String;

    final claims = _decodeJwtPayload(accessToken);
    final userId = claims['sub'] as String? ?? '';
    final normalizedPhone = normalizePhone(phone);
    await _clearPreviousIdentity();

    await _prefs.setString(_kAccessToken, accessToken);
    await _prefs.setString(_kRefreshToken, refreshToken);
    await _prefs.setString(_kRole, role == UserRole.doctor ? 'doctor' : 'patient');
    await _prefs.setString(_kName, name);
    await _prefs.setString(_kUserId, userId);
    await _prefs.setString(_kPhone, normalizedPhone);

    final isVerified = role == UserRole.patient;
    await _persistProfileFlags(isVerified);

    return AuthState(
      isAuthenticated: true,
      role: role,
      userId: userId,
      name: name,
      phone: normalizedPhone,
      accessToken: accessToken,
      // Newly registered doctors are always "pending" — show pending screen.
      isDoctorVerified: isVerified,
      verificationStatus: role == UserRole.doctor ? 'pending' : null,
      lastSymptomReportId: _prefs.getString(_kLastSymptomReportId),
    );
  }

  /// Attempt to restore a previous session from stored tokens.
  /// Returns null if no token stored or token is expired/invalid.
  Future<AuthState?> tryRestoreSession() async {
    var token = _prefs.getString(_kAccessToken);
    if (token == null || token.isEmpty) return null;

    // Check expiry from JWT claims (no network call)
    final claims = _decodeJwtPayload(token);
    final exp = claims['exp'];
    if (exp != null) {
      final expiry = DateTime.fromMillisecondsSinceEpoch((exp as int) * 1000);
      if (expiry.isBefore(DateTime.now())) {
        final refresh = _prefs.getString(_kRefreshToken);
        if (refresh == null || refresh.isEmpty) {
          await clearSession();
          return null;
        }
        try {
          final response = await _dio.post(
            Endpoints.refresh,
            data: {'refresh_token': refresh},
          );
          final data = response.data as Map<String, dynamic>;
          token = data['access_token'] as String;
          await _prefs.setString(_kAccessToken, token);
          await _prefs.setString(_kRefreshToken, data['refresh_token'] as String);
          await _prefs.setString(_kRole, data['role'] as String);
        } catch (_) {
          await clearSession();
          return null;
        }
      }
    }

    var roleStr = _prefs.getString(_kRole) ?? 'patient';
    var name = _prefs.getString(_kName);
    var phone = _prefs.getString(_kPhone);
    var isVerified = _prefs.getBool(_kDoctorVerified) ??
        (roleStr != 'doctor'); // safe default: doctors stay gated
    String? verificationStatus;

    // Refresh from the server so verification status is never guessed.
    try {
      final profile = await _fetchProfile(token);
      if (profile != null) {
        roleStr = (profile['role'] as String?) ?? roleStr;
        name = (profile['name'] as String?) ?? name;
        phone = (profile['phone'] as String?) ?? phone;
        isVerified = roleStr == 'doctor'
            ? (profile['verification_status'] == 'verified')
            : true;
        verificationStatus = roleStr == 'doctor'
            ? (profile['verification_status'] as String?)
            : null;
        await _prefs.setString(_kRole, roleStr);
        if (name != null) await _prefs.setString(_kName, name);
        if (phone != null) await _prefs.setString(_kPhone, phone);
        await _persistProfileFlags(isVerified);
      }
    } on _InvalidTokenException {
      await clearSession();
      return null;
    } catch (_) {
      // Offline/unreachable: use cached profile. Verification stays gated.
    }

    return AuthState(
      isAuthenticated: true,
      role: roleStr == 'doctor' ? UserRole.doctor : UserRole.patient,
      userId: _prefs.getString(_kUserId) ?? (claims['sub'] as String? ?? ''),
      name: name,
      phone: phone,
      accessToken: token,
      isDoctorVerified: isVerified,
      verificationStatus: verificationStatus,
      lastSymptomReportId: _prefs.getString(_kLastSymptomReportId),
      lastConsultationId: _prefs.getString(_kLastConsultationId),
      lastConsultationDoctorName: _prefs.getString(_kLastConsultationDoctorName),
    );
  }

  /// Persist last active consultation details.
  Future<void> saveLastConsultation(String consultationId, String doctorName) async {
    await _prefs.setString(_kLastConsultationId, consultationId);
    await _prefs.setString(_kLastConsultationDoctorName, doctorName);
  }

  /// Persist the most recent assessment/symptom-report id so a later
  /// consultation can link back to it (`assessment_id` == `symptom_report_id`).
  Future<void> saveLastSymptomReportId(String? id) async {
    if (id == null || id.isEmpty) {
      await _prefs.remove(_kLastSymptomReportId);
    } else {
      await _prefs.setString(_kLastSymptomReportId, id);
    }
  }

  /// Get map of doctorId -> consultation details.
  Map<String, dynamic> getDoctorConsultations() {
    final raw = _prefs.getString(_kDoctorConsultations);
    if (raw == null || raw.isEmpty) return {};
    try {
      return jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return {};
    }
  }

  /// Find existing consultation ID for a doctor.
  String? getConsultationIdForDoctor(String doctorId) {
    final map = getDoctorConsultations();
    final entry = map[doctorId];
    if (entry is Map<String, dynamic>) {
      return entry['consultationId'] as String?;
    }
    return null;
  }

  /// Remove cached doctor→consultation entries pointing at a closed thread.
  Future<void> removeConsultationByConsultationId(String consultationId) async {
    final map = getDoctorConsultations();
    final keys = map.entries
        .where((entry) =>
            entry.value is Map &&
            (entry.value as Map)['consultationId'] == consultationId)
        .map((entry) => entry.key)
        .toList();
    if (keys.isEmpty) return;
    for (final key in keys) {
      map.remove(key);
    }
    await _prefs.setString(_kDoctorConsultations, jsonEncode(map));
  }

  /// Save consultation for a specific doctor so returning to them reuses the thread.
  Future<void> saveDoctorConsultation({
    required String doctorId,
    required String consultationId,
    required String doctorName,
    String? specialty,
  }) async {
    final map = getDoctorConsultations();
    map[doctorId] = {
      'consultationId': consultationId,
      'doctorName': doctorName,
      'doctorId': doctorId,
      'specialty': specialty,
      'updatedAt': DateTime.now().toIso8601String(),
    };
    await _prefs.setString(_kDoctorConsultations, jsonEncode(map));
    await saveLastConsultation(consultationId, doctorName);
  }

  /// Clear all stored auth data (logout).
  Future<void> clearSession() async {
    final chatKeys = _prefs
        .getKeys()
        .where((key) => key.startsWith('chat_history_'))
        .toList();
    await Future.wait([
      _prefs.remove(_kAccessToken),
      _prefs.remove(_kRefreshToken),
      _prefs.remove(_kRole),
      _prefs.remove(_kName),
      _prefs.remove(_kPhone),
      _prefs.remove(_kUserId),
      _prefs.remove(_kLastConsultationId),
      _prefs.remove(_kLastConsultationDoctorName),
      _prefs.remove(_kDoctorConsultations),
      _prefs.remove(_kLastSymptomReportId),
      _prefs.remove(_kDoctorVerified),
      ...chatKeys.map(_prefs.remove),
    ]);
  }
}

/// Provider — requires sharedPreferencesProvider override in ProviderScope.
final authServiceProvider = Provider<AuthService>((ref) {
  throw UnimplementedError(
    'authServiceProvider requires dioProvider and sharedPreferencesProvider',
  );
});
