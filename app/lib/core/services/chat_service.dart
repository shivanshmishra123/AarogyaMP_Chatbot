// AarogyaMP — WebSocket Chat Service (M2 — Person C)
// Manages a single WebSocket connection per consultation room.
//
// Connection: ws://host/ws/chat/{consultationId}?token=<jwt>
// Send:    {"type": "text", "content": "..."}
// Receive: {id, consultation_id, sender_role, message_type, text, file_path, timestamp}
//
// Reconnect strategy (Reference §14):
//   On disconnect → wait → re-fetch HTTP history → reopen WS.
//   Max 3 attempts, exponential backoff: 1s, 2s, 4s.
//   After 3 failures the stream emits a ChatServiceEvent.connectionFailed.

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:dio/dio.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'consultation_service.dart';

// Events emitted on the message stream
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

class ChatService {
  final ConsultationService _consultationService;
  final String _wsBaseUrl;

  WebSocketChannel? _channel;
  StreamSubscription? _sub;
  final _controller = StreamController<ChatServiceEvent>.broadcast();

  String? _consultationId;
  String? _token;
  int _reconnectAttempts = 0;
  static const _maxReconnectAttempts = 3;
  bool _disposed = false;
  bool _consultationClosed = false;
  Timer? _reconnectTimer;

  ChatService(this._consultationService, this._wsBaseUrl);

  Stream<ChatServiceEvent> get events => _controller.stream;

  /// Connect to a consultation room.
  /// Step 1: load HTTP history (so we never miss messages).
  /// Step 2: open WebSocket.
  Future<void> connect(String consultationId, String token) async {
    _reconnectTimer?.cancel();
    _consultationId = consultationId;
    _token = token;
    _reconnectAttempts = 0;
    _disposed = false;
    _consultationClosed = false;
    _sub?.cancel();
    _channel?.sink.close();
    _channel = null;

    // Load existing history first
    await _loadHistory();
    _openSocket();
  }

  Future<void> _loadHistory() async {
    try {
      final messages = await _consultationService.getMessages(
        _consultationId!,
        limit: 100,
      );
      if (!_disposed) {
        _controller.add(ChatHistoryLoaded(messages));
      }
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) {
        if (!_disposed) {
          _controller.add(ChatHistoryLoaded(const []));
          _controller.add(ChatConnectionStatus(
            connected: false,
            error: 'Consultation session not found.',
          ));
        }
      } else if (!_disposed) {
        // Non-404 failures still release the UI's history spinner.
        _controller.add(ChatHistoryLoaded(const []));
      }
    } catch (_) {
      // History load failure is non-fatal — release the spinner and open WS.
      if (!_disposed) {
        _controller.add(ChatHistoryLoaded(const []));
      }
    }
  }

  void _openSocket() {
    if (_disposed || _consultationId == null || _token == null) return;

    final uri = Uri.parse('$_wsBaseUrl/ws/chat/$_consultationId?token=$_token');
    try {
      _channel = WebSocketChannel.connect(uri);
      _sub?.cancel();
      _sub = _channel!.stream.listen(
        _onData,
        onError: _onError,
        onDone: _onDone,
        cancelOnError: false,
      );
      _channel!.ready.then((_) async {
        if (_disposed) return;
        _reconnectAttempts = 0;
        _controller.add(ChatConnectionStatus(connected: true));
        // Close the history/socket gap: fetch once more after the socket is
        // live. Duplicates are deduped by message id in ChatScreen.
        await _loadHistory();
      }).catchError((_) {
        _scheduleReconnect();
      });
    } catch (e) {
      _scheduleReconnect();
    }
  }

  void _onData(dynamic raw) {
    if (_disposed) return;
    try {
      final map = jsonDecode(raw as String) as Map<String, dynamic>;
      if (map['error'] != null) {
        final code = map['error'].toString();
        if (code == 'consultation_closed') {
          _consultationClosed = true;
          _sub?.cancel();
          _channel?.sink.close();
          _controller.add(ChatConsultationClosed(reason: 'doctor_closed'));
          return;
        }
        _controller.add(ChatServerError(_friendlyServerError(code)));
        return;
      }
      // Server control frame: doctor closed the consultation.
      if (map['event'] == 'consultation_closed') {
        _consultationClosed = true;
        _sub?.cancel();
        _channel?.sink.close();
        _controller.add(ChatConsultationClosed(reason: map['reason'] as String?));
        return;
      }
      final msg = ChatMessageModel.fromWsBroadcast(map);
      _controller.add(ChatMessageReceived(msg));
    } catch (_) {
      // Malformed frame — skip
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
      default:
        return 'Message could not be sent.';
    }
  }

  void _onError(Object error) {
    if (!_disposed) {
      _controller.add(ChatConnectionStatus(connected: false, error: error.toString()));
    }
    _scheduleReconnect();
  }

  void _onDone() {
    if (_consultationClosed) return;
    final code = _channel?.closeCode;
    if (code == 1008) {
      if (!_disposed) {
        _controller.add(ChatConnectionStatus(
          connected: false,
          error: 'Consultation session not found or access denied.',
        ));
      }
      return;
    }
    if (!_disposed) {
      _controller.add(ChatConnectionStatus(connected: false));
    }
    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    if (_consultationClosed || _disposed) return;
    if (_reconnectTimer?.isActive ?? false) return;
    if (_reconnectAttempts >= _maxReconnectAttempts) {
      _controller.add(ChatConnectionStatus(
        connected: false,
        error: 'Connection lost. Pull down to refresh.',
      ));
      return;
    }
    final delay = Duration(seconds: pow(2, _reconnectAttempts).toInt()); // 1s, 2s, 4s
    _reconnectAttempts++;
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(delay, () async {
      _reconnectTimer = null;
      if (_disposed || _consultationClosed) return;
      await _loadHistory();
      _openSocket();
    });
  }

  /// Send a text message over the open WebSocket.
  void sendText(String text) {
    sendMessage('text', text);
  }

  /// Send any supported message type (`text`, `voice`, `image`, `document`).
  void sendMessage(String type, String content) {
    if (_channel == null) return;
    try {
      _channel!.sink.add(jsonEncode({'type': type, 'content': content}));
    } catch (_) {
      // Channel closed — reconnect will handle
    }
  }

  /// Disconnect and clean up. Call from widget dispose().
  void disconnect() {
    _disposed = true;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _sub?.cancel();
    _channel?.sink.close();
    _channel = null;
  }

  void dispose() {
    disconnect();
    _controller.close();
  }
}
