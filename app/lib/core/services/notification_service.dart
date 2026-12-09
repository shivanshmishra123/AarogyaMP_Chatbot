// AarogyaMP — ntfy in-app notification subscription (live mode only).
//
// The backend posts to `aarogyamp-patient-<id>` and `aarogyamp-doctor-<id>`.
// ntfy exposes a WebSocket stream per topic at `<base>/<topic>/ws`.
//
// Configure the reachable ntfy host at build time:
//   flutter run --dart-define=NTFY_BASE_URL=http://192.168.1.15:8080
//
// On a physical Android phone with USB debugging, `adb reverse tcp:8080 tcp:8080`
// makes the default `http://localhost:8080` work.

import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import '../api/endpoints.dart';

const String _ntfyBaseUrl = String.fromEnvironment(
  'NTFY_BASE_URL',
  defaultValue: 'http://localhost:8080',
);

class AppNotification {
  final String title;
  final String message;
  final String topic;

  const AppNotification({
    required this.title,
    required this.message,
    required this.topic,
  });
}

class NotificationService {
  final Map<String, WebSocketChannel> _channels = {};
  final Map<String, StreamSubscription> _subscriptions = {};
  final Map<String, Timer> _reconnectTimers = {};
  final _controller = StreamController<AppNotification>.broadcast();

  Set<String> _topics = {};
  bool _disposed = false;

  Stream<AppNotification> get events => _controller.stream;

  /// Fetch the per-user, secret-derived topic from the backend.
  Future<String?> fetchTopic(Dio dio) async {
    try {
      final response = await dio.get(Endpoints.notificationTopic);
      final data = response.data;
      if (data is Map && data['topic'] is String) {
        return data['topic'] as String;
      }
    } catch (_) {
      // Leave the app unsubscribed rather than falling back to a guessable id.
    }
    return null;
  }

  String get _wsBase {
    var base = _ntfyBaseUrl.trim();
    if (base.endsWith('/')) base = base.substring(0, base.length - 1);
    if (base.startsWith('https://')) {
      return 'wss://${base.substring('https://'.length)}';
    }
    if (base.startsWith('http://')) {
      return 'ws://${base.substring('http://'.length)}';
    }
    return base;
  }

  void connect(List<String> topics) {
    if (_disposed) return;
    final next = topics.where((t) => t.trim().isNotEmpty).toSet();
    if (next.isEmpty) {
      disconnect();
      return;
    }
    if (_sameTopics(next)) return;
    disconnect();
    _topics = next;
    for (final topic in next) {
      _openTopic(topic);
    }
  }

  bool _sameTopics(Set<String> next) =>
      next.length == _topics.length && next.every(_topics.contains);

  void _openTopic(String topic) {
    if (_disposed) return;
    _reconnectTimers.remove(topic)?.cancel();
    try {
      final uri = Uri.parse('$_wsBase/$topic/ws');
      final channel = WebSocketChannel.connect(uri);
      _channels[topic] = channel;
      _subscriptions[topic] = channel.stream.listen(
        (raw) => _onData(topic, raw),
        onError: (_) => _scheduleReconnect(topic),
        onDone: () => _scheduleReconnect(topic),
        cancelOnError: false,
      );
    } catch (_) {
      _scheduleReconnect(topic);
    }
  }

  void _onData(String topic, dynamic raw) {
    if (_disposed) return;
    try {
      final map = jsonDecode(raw as String) as Map<String, dynamic>;
      if (map['event'] != 'message') return;
      final title = (map['title'] as String?)?.trim();
      final message = (map['message'] as String?)?.trim();
      if (message == null || message.isEmpty) return;
      _controller.add(
        AppNotification(
          title: (title == null || title.isEmpty) ? 'AarogyaMP' : title,
          message: message,
          topic: topic,
        ),
      );
    } catch (_) {
      // Ignore malformed/keepalive frames.
    }
  }

  void _scheduleReconnect(String topic) {
    if (_disposed || !_topics.contains(topic)) return;
    _subscriptions.remove(topic)?.cancel();
    _channels.remove(topic)?.sink.close();
    _reconnectTimers[topic]?.cancel();
    _reconnectTimers[topic] = Timer(const Duration(seconds: 5), () {
      if (!_disposed && _topics.contains(topic)) _openTopic(topic);
    });
  }

  void disconnect() {
    _topics = {};
    for (final timer in _reconnectTimers.values) {
      timer.cancel();
    }
    _reconnectTimers.clear();
    for (final sub in _subscriptions.values) {
      sub.cancel();
    }
    _subscriptions.clear();
    for (final channel in _channels.values) {
      channel.sink.close();
    }
    _channels.clear();
  }

  void dispose() {
    _disposed = true;
    disconnect();
    _controller.close();
  }
}

final notificationServiceProvider = Provider<NotificationService>((ref) {
  final service = NotificationService();
  ref.onDispose(service.dispose);
  return service;
});
