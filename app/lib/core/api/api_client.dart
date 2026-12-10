// AarogyaMP — Dio HTTP client with auth interceptor.
//
// API_BASE_URL and WS_BASE_URL are injected via --dart-define:
//   flutter run --dart-define=USE_MOCKS=false \
//     --dart-define=API_BASE_URL=http://192.168.x.x:8000 \
//     --dart-define=WS_BASE_URL=ws://192.168.x.x:8000
//
// USE_MOCKS defaults to false. Release builds must never silently ship mock data.

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../providers/shared_preferences_provider.dart';

const String _apiBaseUrl = String.fromEnvironment(
  'API_BASE_URL',
  defaultValue: 'http://localhost:8000',
);

const String _wsBaseUrl = String.fromEnvironment(
  'WS_BASE_URL',
  defaultValue: 'ws://localhost:8000',
);

const String kApiBaseUrl = _apiBaseUrl;
const String kWsBaseUrl = _wsBaseUrl;

class AuthInterceptor extends Interceptor {
  final SharedPreferences _prefs;
  static const _kAccessToken = 'auth_access_token';
  static const _kRefreshToken = 'auth_refresh_token';

  static void Function()? onUnauthorized;
  static void Function(String accessToken)? onTokenRefreshed;

  Future<String?>? _refreshInFlight;
  String? _refreshInFlightFor;

  AuthInterceptor(this._prefs);

  static const _identityKeys = [
    'auth_access_token',
    'auth_refresh_token',
    'auth_role',
    'auth_name',
    'auth_phone',
    'auth_user_id',
    'auth_doctor_verified',
    'auth_last_consultation_id',
    'auth_last_consultation_doctor_name',
    'auth_doctor_consultations_map',
    'auth_last_symptom_report_id',
  ];

  Future<void> _clearSession() async {
    final chatKeys = _prefs.getKeys().where((k) => k.startsWith('chat_history_')).toList();
    await Future.wait([
      for (final key in _identityKeys) _prefs.remove(key),
      for (final key in chatKeys) _prefs.remove(key),
    ]);
  }

  RequestOptions _cloneWithToken(RequestOptions src, String token) {
    return RequestOptions(
      path: src.path,
      method: src.method,
      baseUrl: src.baseUrl,
      queryParameters: Map<String, dynamic>.from(src.queryParameters),
      data: src.data,
      headers: {...src.headers, 'Authorization': 'Bearer $token'},
      extra: {...src.extra, '__retried_after_refresh': true},
      connectTimeout: src.connectTimeout,
      sendTimeout: src.sendTimeout,
      receiveTimeout: src.receiveTimeout,
      contentType: src.contentType,
      responseType: src.responseType,
      validateStatus: src.validateStatus,
      receiveDataWhenStatusError: src.receiveDataWhenStatusError,
      followRedirects: src.followRedirects,
      maxRedirects: src.maxRedirects,
      listFormat: src.listFormat,
    );
  }

  Future<String?> _refreshAccessToken(String refreshToken) async {
    final existing = _refreshInFlight;
    if (existing != null && _refreshInFlightFor == refreshToken) {
      return existing;
    }
    final future = () async {
      final dio = Dio(BaseOptions(
        baseUrl: _apiBaseUrl,
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 15),
        headers: {'Content-Type': 'application/json'},
      ));
      final response = await dio.post('/api/auth/refresh', data: {'refresh_token': refreshToken});
      // Abort if logout/new-login changed the stored refresh token meanwhile.
      if (_prefs.getString(_kRefreshToken) != refreshToken) return null;
      final data = response.data as Map<String, dynamic>;
      final newAccess = data['access_token'] as String;
      final newRefresh = data['refresh_token'] as String;
      await _prefs.setString(_kAccessToken, newAccess);
      await _prefs.setString(_kRefreshToken, newRefresh);
      onTokenRefreshed?.call(newAccess);
      return newAccess;
    }();
    _refreshInFlight = future;
    _refreshInFlightFor = refreshToken;
    try {
      return await future;
    } finally {
      if (identical(_refreshInFlight, future)) {
        _refreshInFlight = null;
        _refreshInFlightFor = null;
      }
    }
  }

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    final token = _prefs.getString(_kAccessToken);
    if (token != null && token.isNotEmpty) {
      options.headers['Authorization'] = 'Bearer $token';
    }
    handler.next(options);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) async {
    final is401 = err.response?.statusCode == 401;
    final alreadyRetried = err.requestOptions.extra['__retried_after_refresh'] == true;
    if (!is401 || alreadyRetried) {
      handler.next(err);
      return;
    }

    final sent = err.requestOptions.headers['Authorization']?.toString();
    final stored = _prefs.getString(_kAccessToken);

    // A newer token is already stored (another request refreshed, or the user
    // re-logged in): retry this request with it instead of failing it.
    if (sent != null && stored != null && stored.isNotEmpty && sent != 'Bearer $stored') {
      try {
        final retryDio = Dio(BaseOptions(
          baseUrl: err.requestOptions.baseUrl,
          connectTimeout: err.requestOptions.connectTimeout,
          receiveTimeout: err.requestOptions.receiveTimeout,
          sendTimeout: err.requestOptions.sendTimeout,
        ));
        final response = await retryDio.fetch(_cloneWithToken(err.requestOptions, stored));
        handler.resolve(response);
      } on DioException catch (retryErr) {
        handler.next(retryErr);
      }
      return;
    }

    final refresh = _prefs.getString(_kRefreshToken);
    if (refresh == null || refresh.isEmpty) {
      await _clearSession();
      onUnauthorized?.call();
      handler.next(err);
      return;
    }

    String? newAccess;
    try {
      newAccess = await _refreshAccessToken(refresh);
    } catch (_) {
      newAccess = null;
    }
    if (newAccess == null) {
      // Refresh itself failed (or the session changed underneath us). Only
      // clear if the stored identity is still the one we tried to refresh.
      if (_prefs.getString(_kRefreshToken) == refresh) {
        await _clearSession();
        onUnauthorized?.call();
      }
      handler.next(err);
      return;
    }

    try {
      final retryDio = Dio(BaseOptions(
        baseUrl: err.requestOptions.baseUrl,
        connectTimeout: err.requestOptions.connectTimeout,
        receiveTimeout: err.requestOptions.receiveTimeout,
        sendTimeout: err.requestOptions.sendTimeout,
      ));
      final response = await retryDio.fetch(_cloneWithToken(err.requestOptions, newAccess));
      handler.resolve(response);
    } on DioException catch (retryErr) {
      // A transient retry failure must not destroy a just-refreshed session.
      handler.next(retryErr);
    }
  }
}

Dio buildBareDio() {
  return Dio(
    BaseOptions(
      baseUrl: _apiBaseUrl,
      connectTimeout: const Duration(seconds: 90),
      receiveTimeout: const Duration(seconds: 90),
      sendTimeout: const Duration(seconds: 60),
      headers: {'Content-Type': 'application/json'},
    ),
  );
}

Dio _buildAuthenticatedDio(SharedPreferences prefs) {
  final dio = Dio(
    BaseOptions(
      baseUrl: _apiBaseUrl,
      connectTimeout: const Duration(seconds: 90),
      receiveTimeout: const Duration(seconds: 90),
      sendTimeout: const Duration(seconds: 60),
      headers: {'Content-Type': 'application/json'},
    ),
  );
  dio.interceptors.add(AuthInterceptor(prefs));
  return dio;
}

final dioProvider = Provider<Dio>((ref) {
  const useMocks = bool.fromEnvironment('USE_MOCKS', defaultValue: false);
  if (useMocks) {
    return buildBareDio();
  }
  final prefs = ref.watch(sharedPreferencesProvider);
  return _buildAuthenticatedDio(prefs);
});
