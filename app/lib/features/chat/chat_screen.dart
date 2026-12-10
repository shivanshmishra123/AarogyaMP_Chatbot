// AarogyaMP — Chat Screen (M2 — Person C)
// USE_MOCKS=true  → local-only messages (no simulated doctor reply)
// USE_MOCKS=false → real WebSocket via ChatService + ConsultationService history
//
// Flow (live):
//   1. initState → ChatService.connect(consultationId, token)
//   2. ChatService loads HTTP history first (ChatHistoryLoaded event)
//   3. ChatService opens WS (ChatConnectionStatus connected=true)
//   4. Incoming messages arrive as ChatMessageReceived events
//   5. User sends → ChatService.sendText()
//   6. dispose → ChatService.disconnect()
import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_sound/flutter_sound.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import '../../core/api/api_client.dart';
import '../../core/providers/auth_provider.dart';
import '../../core/providers/shared_preferences_provider.dart';
import '../../core/router/app_router.dart';
import '../../core/services/chat_service.dart';
import '../../core/services/consultation_service.dart';
import '../../core/theme/app_theme.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Chat Screen
// ─────────────────────────────────────────────────────────────────────────────
class ChatScreen extends ConsumerStatefulWidget {
  final String consultationId;
  final String? doctorName;
  final String? doctorId;
  final bool readOnly;

  const ChatScreen({
    super.key,
    required this.consultationId,
    this.doctorName,
    this.doctorId,
    this.readOnly = false,
  });

  @override
  ConsumerState<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends ConsumerState<ChatScreen> {
  static const _useMocks = bool.fromEnvironment('USE_MOCKS', defaultValue: false);

  final _controller = TextEditingController();
  final _scrollController = ScrollController();
  bool _isSending = false;

  // Unified message state (cached locally and synced with server in live mode)
  final List<ChatMessageModel> _messages = [];
  StreamSubscription<ChatServiceEvent>? _eventSub;
  bool _wsConnected = false;
  String? _wsError;
  bool _isHistoryLoaded = false;
  String _myRole = 'patient';
  bool _serverClosed = false;
  String? _lastPendingMessageId;
  late final String _cacheKey;

  bool _isUploading = false;
  bool _isRecording = false;
  bool _recorderOpened = false;
  bool _playerOpened = false;
  FlutterSoundRecorder? _recorder;
  FlutterSoundPlayer? _player;
  Timer? _recordTimer;
  Timer? _elapsedTimer;
  String? _pendingVoicePath;
  int _pendingVoiceSeconds = 0;
  late final ChatService _chatService;

  @override
  void initState() {
    super.initState();
    final auth = ref.read(authProvider);
    _myRole = auth.role == UserRole.doctor ? 'doctor' : 'patient';
    _cacheKey =
        'chat_history_${auth.userId ?? 'anonymous'}_${widget.consultationId}';
    _chatService = ChatService(
      ref.read(consultationServiceProvider),
      kWsBaseUrl,
      tokenProvider: () =>
          ref.read(sharedPreferencesProvider).getString('auth_access_token') ??
          ref.read(authProvider).accessToken,
    );
    _loadCachedMessages();
    final docName = widget.doctorName ?? 'Doctor';
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_myRole != 'patient' || widget.doctorId == null) return;
      ref.read(authProvider.notifier).saveDoctorConsultation(
        doctorId: widget.doctorId!,
        consultationId: widget.consultationId,
        doctorName: docName,
      );
    });
    if (!_useMocks) {
      if (widget.readOnly) {
        _loadReadOnlyHistory();
      } else {
        _connectLive();
      }
    } else {
      _isHistoryLoaded = true;
    }
  }

  Future<void> _loadReadOnlyHistory() async {
    try {
      final messages = await ref
          .read(consultationServiceProvider)
          .getMessages(widget.consultationId, limit: 100);
      if (!mounted) return;
      setState(() {
        _messages
          ..clear()
          ..addAll(messages);
        _messages.sort((a, b) => a.timestamp.compareTo(b.timestamp));
        _isHistoryLoaded = true;
        _wsConnected = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isHistoryLoaded = true;
        _wsError = 'Could not load the consultation transcript.';
      });
    }
  }

  void _loadCachedMessages() {
    try {
      final prefs = ref.read(sharedPreferencesProvider);
      final raw = prefs.getString(_cacheKey);
      if (raw != null && raw.isNotEmpty) {
        final list = (jsonDecode(raw) as List)
            .map((m) => ChatMessageModel.fromJson(m as Map<String, dynamic>))
            .toList();
        setState(() {
          _messages.clear();
          _messages.addAll(list);
          _isHistoryLoaded = true;
        });
        WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
      }
    } catch (_) {}
  }

  void _persistMessages() {
    try {
      final prefs = ref.read(sharedPreferencesProvider);
      final raw = jsonEncode(_messages.map((m) => m.toJson()).toList());
      prefs.setString(_cacheKey, raw);
    } catch (_) {}
  }

  void _connectLive() {
    final auth = ref.read(authProvider);
    final token = auth.accessToken ?? '';

    _eventSub?.cancel();
    _chatService.connect(widget.consultationId, token);
    _eventSub = _chatService.events.listen(_onChatEvent);
  }

  void _onChatEvent(ChatServiceEvent event) {
    if (!mounted) return;
    switch (event) {
      case ChatHistoryLoaded(:final messages):
        var changed = false;
        setState(() {
          DateTime? serverMax;
          for (final m in messages) {
            if (serverMax == null || m.timestamp.isAfter(serverMax)) serverMax = m.timestamp;
          }
          final beforeCount = _messages.length;
          _messages.removeWhere((m) => m.id.startsWith('msg-') && m.id != _lastPendingMessageId && (serverMax == null || !m.timestamp.isAfter(serverMax)));
          changed = _messages.length != beforeCount;
          for (final msg in messages) {
            changed = _upsertServerMessage(msg) || changed;
          }
          _messages.sort((a, b) => a.timestamp.compareTo(b.timestamp));
          _isHistoryLoaded = true;
        });
        if (changed) _persistMessages();
        WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());

      case ChatMessageReceived(:final message):
        var changed = false;
        setState(() {
          changed = _upsertServerMessage(message);
          if (changed) {
            _messages.sort((a, b) => a.timestamp.compareTo(b.timestamp));
          }
        });
        if (changed) {
          _persistMessages();
          WidgetsBinding.instance
              .addPostFrameCallback((_) => _scrollToBottom());
        }

      case ChatConnectionStatus(:final connected, :final error):
        setState(() {
          _wsConnected = connected;
          _wsError = error == null
              ? null
              : (error.contains('SocketException') || error.contains('WebSocketChannelException') || error.contains('Connection failed')
                  ? 'Connection lost. Reconnecting…'
                  : error);
          if (connected) _isHistoryLoaded = true;
          if (error != null && error.toLowerCase().contains('closed')) {
            _serverClosed = true;
          }
        });

      case ChatConsultationClosed(:final reason):
        ref.read(authProvider.notifier).removeConsultation(widget.consultationId);
        setState(() {
          _serverClosed = true;
          _wsConnected = false;
          _wsError = reason == 'doctor_closed'
              ? 'This consultation was closed by the doctor.'
              : 'This consultation is closed.';
        });

      case ChatServerError(:final message):
        final pendingId = _lastPendingMessageId;
        setState(() {
          if (pendingId != null) {
            _messages.removeWhere((m) => m.id == pendingId);
            _lastPendingMessageId = null;
          }
        });
        _persistMessages();
        _snack(message);
    }
  }

  /// Inserts a server message without creating a duplicate bubble.
  ///
  /// The sender renders an optimistic message with a local `msg-<timestamp>` id,
  /// while the server echoes the persisted message with a UUID. Match on
  /// sender + text + a short time window and replace the optimistic copy.
  bool _upsertServerMessage(ChatMessageModel message) {
    if (message.filePath != null) {
      final byFile = _messages.indexWhere((m) => m.filePath == message.filePath && m.senderRole == message.senderRole);
      if (byFile != -1) {
        final replacedId = _messages[byFile].id;
        _messages[byFile] = message;
        if (_lastPendingMessageId == replacedId) _lastPendingMessageId = null;
        return true;
      }
    }
    final optimisticIndex = _messages.indexWhere(
      (m) =>
          m.id.startsWith('msg-') &&
          m.senderRole == message.senderRole &&
          (m.text ?? '') == (message.text ?? '') &&
          message.timestamp.toUtc().difference(m.timestamp.toUtc()).inSeconds.abs() <= 30,
    );
    if (optimisticIndex != -1) {
      final replacedId = _messages[optimisticIndex].id;
      _messages[optimisticIndex] = message;
      if (_lastPendingMessageId == replacedId) {
        _lastPendingMessageId = null;
      }
      return true;
    }
    if (_messages.any((m) => m.id == message.id)) return false;
    _messages.add(message);
    return true;
  }

  @override
  void dispose() {
    _eventSub?.cancel();
    _recordTimer?.cancel();
    _elapsedTimer?.cancel();
    if (_isRecording) {
      _recorder?.stopRecorder().catchError((_) => null);
    }
    if (_recorderOpened) {
      _recorder?.closeRecorder();
    }
    if (_playerOpened) {
      _player?.closePlayer();
    }
    if (!_useMocks) {
      _chatService.dispose();
    }
    _controller.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  // ── Send ──────────────────────────────────────────────────────────────────

  void _send() async {
    final text = _controller.text.trim();
    if (text.isEmpty || _isSending) return;
    if (!_useMocks && !_wsConnected) {
      _connectLive();
      _snack('Not connected — message queued and will send on reconnect.');
    }
    setState(() => _isSending = true);
    _controller.clear();

    final newMsg = ChatMessageModel(
      id: 'msg-${DateTime.now().millisecondsSinceEpoch}',
      consultationId: widget.consultationId,
      senderRole: _myRole,
      messageType: 'text',
      text: text,
      timestamp: DateTime.now(),
    );

    setState(() {
      _messages.add(newMsg);
      _lastPendingMessageId = newMsg.id;
    });
    _persistMessages();
    _scrollToBottom();

    final docName = widget.doctorName ?? 'Doctor';
    if (_myRole == 'patient' && widget.doctorId != null) {
      ref.read(authProvider.notifier).saveDoctorConsultation(
        doctorId: widget.doctorId!,
        consultationId: widget.consultationId,
        doctorName: docName,
      );
    }

    if (!_useMocks) {
      _chatService.sendText(text);
    }
    if (mounted) setState(() => _isSending = false);
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        );
      }
    });
  }

  // ── Attachments ───────────────────────────────────────────────────────────

  void _showAttachmentSheet() {
    showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library_outlined, color: AppColors.primary),
              title: const Text('Photo'),
              onTap: () {
                Navigator.pop(sheetContext);
                _pickImage();
              },
            ),
            ListTile(
              leading: const Icon(Icons.insert_drive_file_outlined, color: AppColors.primary),
              title: const Text('Document'),
              onTap: () {
                Navigator.pop(sheetContext);
                _pickFile();
              },
            ),
            ListTile(
              leading: const Icon(Icons.audiotrack_rounded, color: AppColors.primary),
              title: const Text('Audio file'),
              onTap: () {
                Navigator.pop(sheetContext);
                _pickFile(audioOnly: true);
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pickImage() async {
    try {
      final picked = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        imageQuality: 85,
      );
      if (picked == null) return;
      await _sendAttachment(picked.path, picked.name, 'image');
    } catch (_) {
      _snack('Could not pick an image.');
    }
  }

  Future<void> _pickFile({bool audioOnly = false}) async {
    try {
      final result = await FilePicker.platform.pickFiles(
        allowMultiple: false,
        type: audioOnly ? FileType.audio : FileType.any,
      );
      final picked = result?.files.single;
      final path = picked?.path;
      if (picked == null) return;
      if (path == null) {
        _snack('This file cannot be sent from this platform.');
        return;
      }
      await _sendAttachment(path, picked.name, _guessAttachmentType(picked.name));
    } catch (_) {
      _snack('Could not pick a file.');
    }
  }

  String _guessAttachmentType(String name) {
    final lower = name.toLowerCase();
    if (RegExp(r'\.(png|jpe?g|webp|gif)$').hasMatch(lower)) return 'image';
    if (RegExp(r'\.(m4a|aac|mp3|wav|ogg|opus)$').hasMatch(lower)) return 'voice';
    return 'document';
  }

  Future<void> _sendAttachment(
    String localPath,
    String fileName,
    String fallbackType,
  ) async {
    if (!mounted) return;
    setState(() => _isUploading = true);
    try {
      if (_useMocks) {
        _addLocalAttachment(localPath, fallbackType);
        return;
      }
      final upload = await ref.read(consultationServiceProvider).uploadAttachment(
            consultationId: widget.consultationId,
            localPath: localPath,
            fileName: fileName,
          );
      if (!mounted) return;
      final pending = ChatMessageModel(
        id: 'msg-${DateTime.now().millisecondsSinceEpoch}',
        consultationId: widget.consultationId,
        senderRole: _myRole,
        messageType: upload.messageType,
        filePath: upload.filePath,
        timestamp: DateTime.now(),
      );
      setState(() {
        _messages.add(pending);
        _lastPendingMessageId = pending.id;
      });
      _persistMessages();
      _scrollToBottom();
      if (!_wsConnected) _connectLive();
      _chatService.sendMessage(upload.messageType, upload.filePath);
    } catch (_) {
      _snack('Could not send the attachment.');
    } finally {
      if (mounted) setState(() => _isUploading = false);
    }
  }

  void _addLocalAttachment(String localPath, String messageType) {
    final msg = ChatMessageModel(
      id: 'msg-${DateTime.now().millisecondsSinceEpoch}',
      consultationId: widget.consultationId,
      senderRole: _myRole,
      messageType: messageType,
      filePath: localPath,
      timestamp: DateTime.now(),
    );
    setState(() {
      _messages.add(msg);
      _lastPendingMessageId = msg.id;
    });
    _persistMessages();
    _scrollToBottom();
  }

  Future<void> _toggleRecording() async {
    if (_isRecording) {
      await _stopRecording(send: false);
      return;
    }

    final permission = await Permission.microphone.request();
    if (!permission.isGranted) {
      _snack('Microphone permission is required to record a voice note.');
      return;
    }

    try {
      _recorder ??= FlutterSoundRecorder();
      if (!_recorderOpened) {
        await _recorder!.openRecorder();
        _recorderOpened = true;
      }
      final dir = await getTemporaryDirectory();
      final path =
          '${dir.path}/voice_${DateTime.now().millisecondsSinceEpoch}.m4a';
      await _recorder!.startRecorder(
        toFile: path,
        codec: Codec.aacMP4,
        bitRate: 64000,
        sampleRate: 16000,
        numChannels: 1,
      );
      if (!mounted) return;
      setState(() {
        _isRecording = true;
        _pendingVoicePath = null;
        _pendingVoiceSeconds = 0;
      });
      _elapsedTimer?.cancel();
      _elapsedTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted || !_isRecording) return;
        setState(() => _pendingVoiceSeconds++);
      });
      // Reference §14: cap voice notes at 2 minutes; stop for review, do not auto-send.
      _recordTimer = Timer(const Duration(minutes: 2), () {
        if (mounted && _isRecording) _stopRecording(send: false);
      });
    } catch (_) {
      _snack('Could not start recording.');
    }
  }

  Future<void> _stopRecording({required bool send}) async {
    _recordTimer?.cancel();
    _recordTimer = null;
    _elapsedTimer?.cancel();
    _elapsedTimer = null;
    String? path;
    try {
      path = await _recorder?.stopRecorder();
    } catch (_) {
      path = null;
    }
    if (!mounted) return;
    if (path == null || path.isEmpty) {
      setState(() => _isRecording = false);
      _snack('Recording could not be saved and was not sent.');
      return;
    }
    setState(() {
      _isRecording = false;
      _pendingVoicePath = path;
    });
    if (send) {
      await _confirmSendPendingVoice();
    }
  }

  Future<void> _confirmSendPendingVoice() async {
    final path = _pendingVoicePath;
    if (path == null) return;
    setState(() => _pendingVoicePath = null);
    await _sendAttachment(path, path.split('/').last, 'voice');
  }

  Future<void> _discardPendingVoice() async {
    final path = _pendingVoicePath;
    setState(() {
      _pendingVoicePath = null;
      _pendingVoiceSeconds = 0;
    });
    if (path != null) {
      try { await File(path).delete(); } catch (_) {}
    }
  }

  Future<void> _previewPendingVoice() async {
    final path = _pendingVoicePath;
    if (path == null) return;
    try {
      _player ??= FlutterSoundPlayer();
      if (!_playerOpened) { await _player!.openPlayer(); _playerOpened = true; }
      if (_player!.isPlaying) { await _player!.stopPlayer(); }
      await _player!.startPlayer(fromURI: path);
    } catch (_) {
      _snack('Could not play the voice note.');
    }
  }

  Future<String> _resolveAttachmentPath(ChatMessageModel message) async {
    final filePath = message.filePath;
    if (filePath == null || filePath.isEmpty) {
      throw StateError('Attachment has no path');
    }
    if (_useMocks || filePath.startsWith('/')) {
      return filePath;
    }
    if (!filePath.startsWith('chat_attachments/')) {
      throw StateError('Untrusted attachment path');
    }
    return ref.read(consultationServiceProvider).downloadAttachment(
          consultationId: widget.consultationId,
          storedPath: filePath,
        );
  }

  Future<void> _handleAttachmentTap(ChatMessageModel message) async {
    try {
      if (message.messageType == 'voice') {
        final path = await _resolveAttachmentPath(message);
        if (!mounted) return;
        _player ??= FlutterSoundPlayer();
        if (!_playerOpened) {
          await _player!.openPlayer();
          _playerOpened = true;
        }
        if (_player!.isPlaying) {
          await _player!.stopPlayer();
        }
        await _player!.startPlayer(fromURI: path);
        return;
      }

      final path = await _resolveAttachmentPath(message);
      if (!mounted) return;

      if (message.messageType == 'image') {
        final bytes = await XFile(path).readAsBytes();
        if (!mounted) return;
        await showDialog<void>(
          context: context,
          builder: (dialogContext) => Dialog(
            backgroundColor: Colors.black,
            child: InteractiveViewer(
              child: Image.memory(bytes, fit: BoxFit.contain),
            ),
          ),
        );
        return;
      }

      final opened = await OpenFilex.open(path);
      if (opened.type != ResultType.done) {
        _snack('Could not open the attachment.');
      }
    } catch (_) {
      _snack('Could not open the attachment.');
    }
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  String _attachmentLabel(String type) {
    switch (type) {
      case 'voice':
        return 'Voice message · tap to play';
      case 'image':
        return 'Photo · tap to view';
      default:
        return 'Document · tap to open';
    }
  }

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final subtitle = (widget.readOnly || _serverClosed)
        ? 'Closed consultation · read-only transcript'
        : _useMocks
            ? 'Consultation · Active thread'
            : _wsConnected
                ? 'Connected'
                : _wsError != null
                    ? 'Disconnected'
                    : 'Connecting...';

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.doctorName ?? 'Chat',
                style: Theme.of(context).textTheme.titleMedium),
            Text(
              subtitle,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: _wsConnected || _useMocks
                        ? AppColors.onSurfaceVariant
                        : AppColors.riskHighText,
                  ),
            ),
          ],
        ),
        leading: BackButton(onPressed: () { if (context.canPop()) { context.pop(); } else { context.go(Routes.patientHome); } }),
      ),
      body: SafeArea(
        child: Column(
          children: [
            // Connection error banner
            if (!_useMocks && _wsError != null)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                color: AppColors.riskHighBg,
                child: Row(
                  children: [
                    const Icon(Icons.wifi_off_rounded,
                        size: 16, color: AppColors.riskHighText),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _wsError!,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: AppColors.riskHighText,
                            ),
                      ),
                    ),
                    if (_wsError!.contains('not found') ||
                        _wsError!.contains('closed'))
                      TextButton(
                        onPressed: () => context.push(Routes.doctorList),
                        child: const Text('Find Doctor',
                            style: TextStyle(
                                fontSize: 12, color: AppColors.primary, fontWeight: FontWeight.bold)),
                      )
                    else
                      TextButton(
                        onPressed: () {
                          setState(() => _wsError = null);
                          if (widget.readOnly) {
                            _loadReadOnlyHistory();
                          } else {
                            _connectLive();
                          }
                        },
                        style: TextButton.styleFrom(
                          padding: EdgeInsets.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: const Text('Reconnect',
                            style: TextStyle(
                                fontSize: 12, color: AppColors.primary)),
                      ),
                  ],
                ),
              ),

            // Message list
            Expanded(
              child: _buildMessageList(),
            ),

            if (_pendingVoicePath != null && !widget.readOnly && !_serverClosed)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                color: AppColors.primaryLight,
                child: Row(
                  children: [
                    IconButton(onPressed: _previewPendingVoice, icon: const Icon(Icons.play_arrow_rounded, color: AppColors.primary)),
                    Expanded(child: Text('Voice note 0:${_pendingVoiceSeconds.toString().padLeft(2, '0')} — review before sending', style: const TextStyle(fontFamily: 'NotoSans', fontSize: 12))),
                    TextButton(onPressed: _discardPendingVoice, child: const Text('Discard')),
                    ElevatedButton(onPressed: _confirmSendPendingVoice, child: const Text('Send')),
                  ],
                ),
              ),
            // Input bar (hidden for closed/read-only transcripts)
            if (widget.readOnly || _serverClosed)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                color: AppColors.surfaceContainerLow,
                child: const Text(
                  'This consultation is closed. The transcript is read-only.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: 'NotoSans',
                    fontSize: 12,
                    color: AppColors.onSurfaceVariant,
                  ),
                ),
              )
            else
              _InputBar(
                controller: _controller,
                isSending: _isSending,
                enabled: _useMocks || _wsConnected,
                isRecording: _isRecording,
                isUploading: _isUploading,
                onAttach: _showAttachmentSheet,
                onMic: _toggleRecording,
                onSend: _send,
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildMessageList() {
    if (!_isHistoryLoaded) {
      return const Center(
          child: CircularProgressIndicator(color: AppColors.primary));
    }
    if (_messages.isEmpty) {
      return Center(
        child: Text(
          'No messages yet.\nSend a message to start the consultation.',
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: AppColors.onSurfaceVariant,
              ),
          textAlign: TextAlign.center,
        ),
      );
    }
    return ListView.builder(
      controller: _scrollController,
      padding: const EdgeInsets.all(16),
      itemCount: _messages.length,
      itemBuilder: (context, i) {
        final m = _messages[i];
        final isMe = m.senderRole == _myRole;
        final isAttachment = m.messageType != 'text';
        return _ChatBubble(
          text: isAttachment
              ? _attachmentLabel(m.messageType)
              : (m.text ?? ''),
          isMe: isMe,
          timestamp: m.timestamp,
          messageType: m.messageType,
          onTap: isAttachment ? () => _handleAttachmentTap(m) : null,
          peerIsDoctor: _myRole == 'patient',
        );
      },
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Sub-widgets
// ─────────────────────────────────────────────────────────────────────────────

class _InputBar extends StatelessWidget {
  final TextEditingController controller;
  final bool isSending;
  final bool enabled;
  final bool isRecording;
  final bool isUploading;
  final VoidCallback onAttach;
  final VoidCallback onMic;
  final VoidCallback onSend;

  const _InputBar({
    required this.controller,
    required this.isSending,
    required this.enabled,
    required this.isRecording,
    required this.isUploading,
    required this.onAttach,
    required this.onMic,
    required this.onSend,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(6, 8, 10, 12),
      decoration: const BoxDecoration(
        color: AppColors.surface,
        border: Border(top: BorderSide(color: AppColors.surfaceBorder)),
      ),
      child: Row(
        children: [
          IconButton(
            onPressed: (enabled && !isUploading) ? onAttach : null,
            tooltip: 'Attach',
            icon: isUploading
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.attach_file_rounded,
                    color: AppColors.primary),
          ),
          Expanded(
            child: TextField(
              controller: controller,
              enabled: enabled && !isRecording,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => enabled ? onSend() : null,
              decoration: InputDecoration(
                hintText: isRecording
                    ? 'Recording… tap the mic to stop'
                    : 'Type a message...',
                filled: true,
                fillColor: AppColors.background,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(24),
                  borderSide: const BorderSide(color: AppColors.surfaceBorder),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(24),
                  borderSide: const BorderSide(color: AppColors.surfaceBorder),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(24),
                  borderSide:
                      const BorderSide(color: AppColors.primary, width: 1.5),
                ),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              ),
              maxLines: null,
            ),
          ),
          IconButton(
            onPressed: enabled ? onMic : null,
            tooltip: isRecording ? 'Stop recording' : 'Record voice note',
            icon: Icon(
              isRecording ? Icons.stop_circle_rounded : Icons.mic_rounded,
              color: isRecording ? AppColors.emergencyRed : AppColors.primary,
            ),
          ),
          GestureDetector(
            onTap: (isSending || !enabled || isRecording) ? null : onSend,
            child: Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: (isSending || !enabled || isRecording)
                    ? AppColors.primary.withValues(alpha: 0.4)
                    : AppColors.primary,
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.send_rounded,
                  color: Colors.white, size: 20),
            ),
          ),
        ],
      ),
    );
  }
}

class _ChatBubble extends StatelessWidget {
  final bool peerIsDoctor;
  final String text;
  final bool isMe;
  final DateTime timestamp;
  final String messageType;
  final VoidCallback? onTap;

  const _ChatBubble({
    this.peerIsDoctor = true,
    required this.text,
    required this.isMe,
    required this.timestamp,
    this.messageType = 'text',
    this.onTap,
  });

  IconData _attachmentIcon(String type) {
    switch (type) {
      case 'voice':
        return Icons.play_circle_outline_rounded;
      case 'image':
        return Icons.image_outlined;
      default:
        return Icons.description_outlined;
    }
  }

  @override
  Widget build(BuildContext context) {
    final timeStr = DateFormat('HH:mm').format(timestamp.toLocal());    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        mainAxisAlignment:
            isMe ? MainAxisAlignment.end : MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (!isMe) ...[
            Container(
              width: 30,
              height: 30,
              decoration: const BoxDecoration(
                  color: AppColors.primaryLight, shape: BoxShape.circle),
              child: Icon(peerIsDoctor ? Icons.medical_services_rounded : Icons.person_rounded,
                  color: AppColors.primary, size: 16),
            ),
            const SizedBox(width: 8),
          ],
          Flexible(
            child: Column(
              crossAxisAlignment:
                  isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: isMe ? AppColors.primary : AppColors.surface,
                    borderRadius: BorderRadius.only(
                      topLeft: const Radius.circular(16),
                      topRight: const Radius.circular(16),
                      bottomLeft: Radius.circular(isMe ? 16 : 4),
                      bottomRight: Radius.circular(isMe ? 4 : 16),
                    ),
                    border: isMe
                        ? null
                        : Border.all(color: AppColors.surfaceBorder),
                  ),
                  child: GestureDetector(
                    onTap: onTap,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (messageType != 'text') ...[
                          Icon(
                            _attachmentIcon(messageType),
                            size: 16,
                            color: isMe ? Colors.white : AppColors.primary,
                          ),
                          const SizedBox(width: 6),
                        ],
                        Flexible(
                          child: Text(
                            text,
                            style: Theme.of(context)
                                .textTheme
                                .bodyMedium
                                ?.copyWith(
                                  color: isMe
                                      ? Colors.white
                                      : AppColors.onSurface,
                                  decoration: onTap != null
                                      ? TextDecoration.underline
                                      : null,
                                ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  timeStr,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: AppColors.onSurfaceVariant,
                        fontSize: 10,
                      ),
                ),
              ],
            ),
          ),
          if (isMe) const SizedBox(width: 8),
        ],
      ),
    );
  }
}

