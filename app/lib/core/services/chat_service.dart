
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import '../api/endpoints.dart';
import 'consultation_service.dart';

sealed class ChatServiceEvent {}

class ChatMessageReceived extends ChatServiceEvent {
  final ChatMessageModel message;
  ChatMessageReceived(this.message);
}

class ChatHistoryLoaded extends ChatServiceEvent {
  final List<ChatMessageModel> messages;
  ChatHistoryLoaded(this.messages);
}

class ChatConnectionStatus extends ChatServiceEvent {
  final bool connected;
  final String? error;
  ChatConnectionStatus({required this.connected, this.error});
}

class ChatConsultationClosed extends ChatServiceEvent {
  final String? reason;
  ChatConsultationClosed({this.reason});
}

class ChatServerError extends ChatServiceEvent {
  final String message;
  ChatServerError(this.message);
}

class _QueuedMessage {
  final String type;
  final String content;
  const _QueuedMessage(this.type, this.content);
}

class ChatService {
  final ConsultationService _consultationService;
  final String _wsBaseUrl;
  final String? Function()? _tokenProvider;

  WebSocketChannel? _channel;
  StreamSubscription? _sub;
  final _controller = StreamController<ChatServiceEvent>.broadcast();
  final Random _random = Random();

  String? _consultationId;
  String? _token;
  int _generation = 0;
  int _reconnectAttempts = 0;
  bool _disposed = false;
  bool _consultationClosed = false;
  Timer? _reconnectTimer;
  Timer? _stableTimer;
  final List<_QueuedMessage> _outbox = [];
  DateTime? _lastKnownTimestamp;
  String? _lastAuthTokenUsed;

  ChatService(
    this._consultationService,
    this._wsBaseUrl, {
    this._tokenProvider,
  });

  Stream<ChatServiceEvent> get events => _controller.stream;

  bool _isCurrent(int generation) =>
      !_disposed && generation == _generation && !_consultationClosed;

  Future<void> connect(String consultationId, String token) async {
    final sameRoom = _consultationId == consultationId;
    _generation++;
    final generation = _generation;
    _reconnectTimer?.cancel();
    _stableTimer?.cancel();
    _consultationId = consultationId;
    _token = token;
    _reconnectAttempts = 0;
    _disposed = false;
    _consultationClosed = false;
    if (!sameRoom) {
      _outbox.clear();
      _lastKnownTimestamp = null;
    }
    _sub?.cancel();
    _channel?.sink.close();
    _channel = null;
    _lastAuthTokenUsed = null;

    await _loadHistory(generation);
    if (_isCurrent(generation)) _openSocket(generation);
  }

  Future<void> _loadHistory(int generation) async {
    if (_consultationId == null) return;
    try {
      final since = _lastKnownTimestamp;
      final messages = since == null
          ? await _consultationService.getMessages(_consultationId!, limit: 100)
          : await _consultationService.getMessages(_consultationId!, limit: 100, since: since);
      if (!_isCurrent(generation)) return;
      for (final m in messages) {
        _noteTimestamp(m.timestamp);
      }
      _controller.add(ChatHistoryLoaded(messages));
    } on DioException catch (e) {
      if (!_isCurrent(generation)) return;
      if (e.response?.statusCode == 404) {
        _controller.add(ChatHistoryLoaded(const []));
        _controller.add(ChatConnectionStatus(
          connected: false,
          error: 'Consultation session not found.',
        ));
      } else {
        _controller.add(ChatHistoryLoaded(const []));
      }
    } catch (_) {
      if (!_isCurrent(generation)) return;
      _controller.add(ChatHistoryLoaded(const []));
    }
  }

  void _noteTimestamp(DateTime ts) {
    final utc = ts.toUtc();
    if (_lastKnownTimestamp == null || utc.isAfter(_lastKnownTimestamp!)) {
      _lastKnownTimestamp = utc;
    }
  }

  void _openSocket(int generation) {
    if (!_isCurrent(generation) || _consultationId == null) return;
    final token = _tokenProvider?.call() ?? _token;
    if (token == null || token.isEmpty) {
      _scheduleReconnect(generation);
      return;
    }
    _lastAuthTokenUsed = token;
    _reconnectTimer?.cancel();
    _stableTimer?.cancel();

    final uri = Uri.parse('$_wsBaseUrl${Endpoints.chatWs(_consultationId!)}');
    try {
      final previous = _channel;
      _sub?.cancel();
      previous?.sink.close();
      final channel = WebSocketChannel.connect(uri);
      _channel = channel;
      _sub = channel.stream.listen(
        (raw) => _onData(generation, channel, raw),
        onError: (_) => _onError(generation, channel),
        onDone: () => _onDone(generation, channel),
        cancelOnError: false,
      );
      channel.ready.then((_) async {
        if (!_isCurrent(generation) || !identical(_channel, channel)) return;
        try {
          channel.sink.add(jsonEncode({'token': token}));
        } catch (_) {
          _scheduleReconnect(generation);
          return;
        }
        if (!_isCurrent(generation) || !identical(_channel, channel)) return;
        _controller.add(ChatConnectionStatus(connected: true));
        _stableTimer?.cancel();
        _stableTimer = Timer(const Duration(seconds: 15), () {
          if (_isCurrent(generation) && identical(_channel, channel)) {
            _reconnectAttempts = 0;
          }
        });
        await _loadHistory(generation);
        _flushOutbox(generation, channel);
      }).catchError((_) {
        if (_isCurrent(generation) && identical(_channel, channel)) {
          _scheduleReconnect(generation);
        }
      });
    } catch (_) {
      _scheduleReconnect(generation);
    }
  }

  void _flushOutbox(int generation, WebSocketChannel channel) {
    while (_outbox.isNotEmpty && _isCurrent(generation) && identical(_channel, channel)) {
      final next = _outbox.first;
      try {
        channel.sink.add(jsonEncode({'type': next.type, 'content': next.content}));
        _outbox.removeAt(0);
      } catch (_) {
        break;
      }
    }
  }

  void _onData(int generation, WebSocketChannel channel, dynamic raw) {
    if (!_isCurrent(generation) || !identical(_channel, channel)) return;
    try {
      final map = jsonDecode(raw as String) as Map<String, dynamic>;
      if (map['error'] != null) {
        final code = map['error'].toString();
        if (code == 'consultation_closed') {
          _consultationClosed = true;
          _stableTimer?.cancel();
          _sub?.cancel();
          _channel?.sink.close();
          _controller.add(ChatConsultationClosed(reason: 'doctor_closed'));
          return;
        }
        _controller.add(ChatServerError(_friendlyServerError(code)));
        return;
      }
      if (map['event'] == 'consultation_closed') {
        _consultationClosed = true;
        _stableTimer?.cancel();
        _sub?.cancel();
        _channel?.sink.close();
        _controller.add(ChatConsultationClosed(reason: map['reason'] as String?));
        return;
      }
      final msg = ChatMessageModel.fromWsBroadcast(map);
      _noteTimestamp(msg.timestamp);
      _controller.add(ChatMessageReceived(msg));
    } catch (_) {
      // Malformed frame — skip.
    }
  }

  String _friendlyServerError(String code) {
    switch (code) {
      case 'rate_limited':
        return 'Slow down — too many messages at once.';
      case 'message_too_long':
        return 'Message is too long.';
      case 'message_not_saved':
        return 'Message could not be saved. Please retry.';
      case 'invalid_attachment_path':
      case 'attachment_not_found':
        return 'Attachment was rejected. Please re-upload.';
      case 'consultation_closed':
        return 'This consultation is closed.';
      case 'doctor_pending_verification':
        return 'Doctor account is pending verification.';
      case 'session_expired':
        return 'Session expired. Please sign in again.';
      case 'too_many_connections':
        return 'Too many active chat connections.';
      default:
        return 'Message could not be sent.';
    }
  }

  void _onError(int generation, WebSocketChannel channel) {
    if (!_isCurrent(generation) || !identical(_channel, channel)) return;
    _controller.add(ChatConnectionStatus(
      connected: false,
      error: 'Connection lost. Reconnecting…',
    ));
    _scheduleReconnect(generation);
  }

  void _onDone(int generation, WebSocketChannel channel) {
    if (!_isCurrent(generation) || !identical(_channel, channel)) return;
    _stableTimer?.cancel();
    if (_consultationClosed) return;
    final code = channel.closeCode;
    if (code == 1008) {
      final fresh = _tokenProvider?.call();
      if (fresh != null && fresh.isNotEmpty && fresh != _lastAuthTokenUsed) {
        _scheduleReconnect(generation);
        return;
      }
      _controller.add(ChatConnectionStatus(
        connected: false,
        error: 'Session expired, consultation closed, or access denied. Sign in again or reopen the chat.',
      ));
      return;
    }
    _controller.add(ChatConnectionStatus(connected: false));
    _scheduleReconnect(generation);
  }

  void _scheduleReconnect(int generation) {
    if (!_isCurrent(generation)) return;
    if (_reconnectTimer?.isActive ?? false) return;
    final baseSeconds = min(30, pow(2, _reconnectAttempts).toInt());
    _reconnectAttempts++;
    final jitterMs = _random.nextInt(500);
    _reconnectTimer = Timer(Duration(seconds: baseSeconds, milliseconds: jitterMs), () async {
      _reconnectTimer = null;
      if (!_isCurrent(generation)) return;
      await _loadHistory(generation);
      if (_isCurrent(generation)) _openSocket(generation);
    });
  }

  void sendText(String text) {
    sendMessage('text', text);
  }

  /// Returns true when the message was sent or queued for delivery.
  bool sendMessage(String type, String content) {
    if (_disposed || _consultationClosed) return false;
    final channel = _channel;
    if (channel != null) {
      try {
        channel.sink.add(jsonEncode({'type': type, 'content': content}));
        return true;
      } catch (_) {
        // Fall through to queueing.
      }
    }
    _outbox.add(_QueuedMessage(type, content));
    return true;
  }

  void disconnect() {
    _generation++;
    _disposed = true;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _stableTimer?.cancel();
    _stableTimer = null;
    _sub?.cancel();
    _channel?.sink.close();
    _channel = null;
    _outbox.clear();
  }

  void dispose() {
    disconnect();
    _controller.close();
  }
}
