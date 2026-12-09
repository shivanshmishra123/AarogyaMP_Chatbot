// AarogyaMP — App entry point (M2 — Person C)
//
// USE_MOCKS build flag:
//   flutter run --dart-define=USE_MOCKS=true   → uses app/lib/mocks/ (default)
//   flutter run --dart-define=USE_MOCKS=false  → wires live API
//
// SharedPreferences initialized here and injected via ProviderScope.overrides
// so all providers can access it synchronously without FutureProvider chains.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:async';
import 'core/api/api_client.dart';
import 'core/providers/auth_provider.dart';
import 'core/router/app_router.dart';
import 'core/services/notification_service.dart';
import 'core/theme/app_theme.dart';
import 'core/providers/shared_preferences_provider.dart';

const bool kUseMocks = bool.fromEnvironment('USE_MOCKS', defaultValue: true);

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Lock to portrait
  SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);

  // Initialize persistent storage (needed for JWT token, session restore)
  final prefs = await SharedPreferences.getInstance();

  runApp(
    ProviderScope(
      overrides: [
        // Inject the SharedPreferences instance so any provider can watch it.
        sharedPreferencesProvider.overrideWithValue(prefs),
      ],
      child: const AarogyaMPApp(),
    ),
  );
}

class AarogyaMPApp extends ConsumerStatefulWidget {
  const AarogyaMPApp({super.key});

  @override
  ConsumerState<AarogyaMPApp> createState() => _AarogyaMPAppState();
}

class _AarogyaMPAppState extends ConsumerState<AarogyaMPApp> {
  final _messengerKey = GlobalKey<ScaffoldMessengerState>();
  StreamSubscription<AppNotification>? _notificationSub;
  String? _subscribedFor;
  int _notificationGeneration = 0;
  Timer? _notificationRetryTimer;

  @override
  void initState() {
    super.initState();
    _notificationSub =
        ref.read(notificationServiceProvider).events.listen(_onNotification);
    unawaited(_syncNotifications(ref.read(authProvider)));
  }

  @override
  void dispose() {
    _notificationSub?.cancel();
    _notificationRetryTimer?.cancel();
    super.dispose();
  }

  void _onNotification(AppNotification notification) {
    _messengerKey.currentState?.showSnackBar(
      SnackBar(
        content: Text('${notification.title}: ${notification.message}'),
        duration: const Duration(seconds: 4),
      ),
    );
  }

  Future<void> _syncNotifications(AuthState auth) async {
    if (kUseMocks) return;
    final generation = ++_notificationGeneration;
    if (!auth.isAuthenticated || auth.userId == null) {
      ref.read(notificationServiceProvider).disconnect();
      _subscribedFor = null;
      return;
    }
    final key = '${auth.role}:${auth.userId}';
    if (_subscribedFor == key) return;

    final topic = await ref
        .read(notificationServiceProvider)
        .fetchTopic(ref.read(dioProvider));
    if (!mounted || generation != _notificationGeneration) return;
    if (topic == null) {
      ref.read(notificationServiceProvider).disconnect();
      _subscribedFor = null;
      _notificationRetryTimer?.cancel();
      _notificationRetryTimer = Timer(const Duration(seconds: 15), () {
        if (mounted) unawaited(_syncNotifications(ref.read(authProvider)));
      });
      return;
    }
    _notificationRetryTimer?.cancel();
    _subscribedFor = key;
    ref.read(notificationServiceProvider).connect([topic]);
  }

  @override
  Widget build(BuildContext context) {
    // Subscribe/re-subscribe whenever the authenticated identity changes.
    ref.listen<AuthState>(authProvider, (_, next) => _syncNotifications(next));

    final router = ref.watch(appRouterProvider);
    final baseTheme = AppTheme.light;
    final theme = baseTheme.copyWith(
      textTheme: GoogleFonts.notoSansTextTheme(baseTheme.textTheme),
    );
    return MaterialApp.router(
      title: 'AarogyaMP',
      theme: theme,
      routerConfig: router,
      scaffoldMessengerKey: _messengerKey,
      debugShowCheckedModeBanner: false,
      builder: (context, child) {
        return ExcludeSemantics(
          child: child ?? const SizedBox.shrink(),
        );
      },
    );
  }
}
