// AarogyaMP — Login Screen (M2 — Person C)
// Real auth: POST /api/auth/login with phone + password.
// Role is determined by the server JWT response — no need to select it here.
// Mock path: USE_MOCKS=true keeps in-memory mock for dev/design review.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../core/theme/app_theme.dart';
import '../../core/providers/auth_provider.dart';
import '../../core/providers/locale_provider.dart';
import '../../core/router/app_router.dart';

class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  final _formKey = GlobalKey<FormState>();
  final _phoneController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _obscurePassword = true;
  bool _isLoading = false;

  static const _useMocks = bool.fromEnvironment('USE_MOCKS', defaultValue: false);

  @override
  void dispose() {
    _phoneController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _isLoading = true);
    try {
      await ref.read(authProvider.notifier).login(
            phone: _phoneController.text.trim(),
            password: _passwordController.text,
            // hintRole only matters in mock mode; server determines real role
            hintRole: UserRole.patient,
          );
      if (!mounted) return;
      _routeAfterLogin();
    } on Exception catch (e) {
      if (!mounted) return;
      final msg = _friendlyError(_detailFrom(e));
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            msg,
            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w500),
          ),
          backgroundColor: AppColors.emergencyRed,
        ),
      );
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _routeAfterLogin() {
    final auth = ref.read(authProvider);
    if (auth.role == UserRole.doctor) {
      if (auth.isDoctorVerified) {
        context.go(Routes.doctorQueue);
      } else {
        context.go(Routes.pendingVerification);
      }
    } else {
      context.go(Routes.patientHome);
    }
  }

  Future<void> _demoDoctorLogin() async {
    setState(() => _isLoading = true);
    try {
      await ref.read(authProvider.notifier).login(
            phone: '9876543210',
            password: 'Doctor@123',
            hintRole: UserRole.doctor,
          );
      if (!mounted) return;
      _routeAfterLogin();
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  String _detailFrom(Object error) {
    if (error is DioException) {
      final data = error.response?.data;
      if (data is Map) {
        final detail = data['detail'];
        if (detail is String && detail.isNotEmpty) return detail;
        final nested = data['error'];
        if (nested is Map && nested['message'] is String) {
          return nested['message'] as String;
        }
      }
      return error.response?.statusCode?.toString() ?? error.toString();
    }
    return error.toString();
  }

  /// Convert raw Dio/server error messages into user-friendly text.
  String _friendlyError(String raw) {
    if (raw.contains('401') || raw.contains('Invalid phone')) {
      return 'Incorrect phone number or password.';
    }
    if (raw.contains('SocketException') || raw.contains('connection')) {
      return 'Cannot reach server. Check your network connection.';
    }
    if (raw.contains('timeout')) {
      return 'Request timed out. Please try again.';
    }
    return 'Login failed. Please try again.';
  }

  @override
  Widget build(BuildContext context) {
    final isHindi = ref.watch(isHindiProvider);
    // Anchor the secondary actions (divider + doctor directory) near the
    // bottom on tall screens instead of leaving a void under the form.
    // 64 = vertical scroll padding; 580 ≈ intrinsic content height.
    final spacerHeight = (MediaQuery.sizeOf(context).height -
            MediaQuery.paddingOf(context).vertical -
            64 -
            580)
        .clamp(16.0, 380.0);

    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
          child: Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 24),
                // Branding + Language Pill
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 48,
                          height: 48,
                          decoration: BoxDecoration(
                            color: AppColors.primary,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: const Icon(Icons.favorite_rounded,
                              color: Colors.white, size: 28),
                        ),
                        const SizedBox(width: 12),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'AarogyaMP',
                              style: Theme.of(context)
                                  .textTheme
                                  .titleLarge
                                  ?.copyWith(
                                    color: AppColors.primary,
                                    fontWeight: FontWeight.w700,
                                  ),
                            ),
                            Text(
                              isHindi ? 'आपका स्वास्थ्य, हमारी प्राथमिकता' : 'Your Health, Our Priority',
                              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                    color: AppColors.onSurfaceVariant,
                                  ),
                            ),
                          ],
                        ),
                      ],
                    ),
                    InkWell(
                      borderRadius: BorderRadius.circular(20),
                      onTap: () => ref.read(isHindiProvider.notifier).toggle(),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: AppColors.surfaceContainer,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: AppColors.surfaceBorder),
                        ),
                        child: Text(
                          isHindi ? 'हिं' : 'EN',
                          style: const TextStyle(
                            fontFamily: 'NotoSans',
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: AppColors.primary,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 40),
                Text(
                  isHindi ? 'लॉगिन करें' : 'Welcome back',
                  style: Theme.of(context).textTheme.headlineMedium,
                ),
                const SizedBox(height: 6),
                Text(
                  isHindi ? 'जारी रखने के लिए विवरण दर्ज करें' : 'Sign in to continue',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: AppColors.onSurfaceVariant,
                      ),
                ),
                if (_useMocks) ...[
                  const SizedBox(height: 12),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF0FFF4),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: AppColors.primary.withValues(alpha: 0.4)),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.info_outline_rounded,
                            size: 14, color: AppColors.primary),
                        const SizedBox(width: 8),
                        Text(
                          'Mock mode — any input works',
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                color: AppColors.primary,
                              ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 28),

                // Phone field
                TextFormField(
                  controller: _phoneController,
                  keyboardType: TextInputType.phone,
                  textInputAction: TextInputAction.next,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(13),
                  ],
                  decoration: const InputDecoration(
                    labelText: 'Phone Number',
                    prefixIcon: Icon(Icons.phone_outlined, size: 20),
                    hintText: '10-digit mobile number',
                  ),
                  validator: (v) {
                    if (v == null || v.trim().isEmpty) {
                      return 'Please enter your phone number';
                    }
                    if (!_useMocks) {
                      var digits = v.replaceAll(RegExp(r'\D'), '');
                      if (digits.length == 12 && digits.startsWith('91')) digits = digits.substring(2);
                      if (digits.length == 11 && digits.startsWith('0')) digits = digits.substring(1);
                      if (digits.length != 10) return 'Phone number must be exactly 10 digits';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 16),

                // Password field
                TextFormField(
                  controller: _passwordController,
                  obscureText: _obscurePassword,
                  textInputAction: TextInputAction.done,
                  onFieldSubmitted: (_) => _submit(),
                  decoration: InputDecoration(
                    labelText: 'Password',
                    prefixIcon:
                        const Icon(Icons.lock_outline_rounded, size: 20),
                    suffixIcon: IconButton(
                      icon: Icon(
                        _obscurePassword
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                        size: 20,
                      ),
                      onPressed: () =>
                          setState(() => _obscurePassword = !_obscurePassword),
                    ),
                  ),
                  validator: (v) {
                    if (v == null || v.isEmpty) return 'Please enter your password';
                    if (!_useMocks && v.length < 6) {
                      return 'Password must be at least 6 characters';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 28),

                // Sign In button (full-width primary CTA, like other screens)
                SizedBox(
                  width: double.infinity,
                  height: 54,
                  child: ElevatedButton(
                    onPressed: _isLoading ? null : _submit,
                    style: ElevatedButton.styleFrom(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    child: _isLoading
                        ? const SizedBox(
                            height: 20,
                            width: 20,
                            child: CircularProgressIndicator(
                                color: Colors.white, strokeWidth: 2.5),
                          )
                        : const Text('Sign In'),
                  ),
                ),
                const SizedBox(height: 16),

                // Register link
                Center(
                  child: TextButton(
                    onPressed: () => context.push(Routes.register),
                    child: RichText(
                      text: TextSpan(
                        text: "Don't have an account? ",
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                              color: AppColors.onSurfaceVariant,
                            ),
                        children: const [
                          TextSpan(
                            text: 'Register',
                            style: TextStyle(
                              color: AppColors.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                SizedBox(height: spacerHeight),

                // Quick Navigation Divider & Action Buttons
                Row(
                  children: [
                    const Expanded(child: Divider()),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Text(
                        isHindi ? 'या' : 'OR',
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.onSurfaceVariant,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const Expanded(child: Divider()),
                  ],
                ),
                const SizedBox(height: 16),

                // Direct Doctor Directory Access
                OutlinedButton.icon(
                  onPressed: () => context.push(Routes.doctorList),
                  icon: const Icon(Icons.medical_services_outlined, color: AppColors.primary),
                  label: Text(isHindi ? 'सत्यापित डॉक्टर खोजें' : 'Browse Verified Doctors'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(double.infinity, 48),
                    side: const BorderSide(color: AppColors.primary, width: 1.5),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    textStyle: const TextStyle(
                      fontFamily: 'NotoSans',
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(height: 10),

                // Instant Guest Access (mock mode only — live mode has no
                // anonymous patient identity, so a fake token would 401)
                if (_useMocks)
                  Center(
                    child: TextButton.icon(
                      onPressed: () {
                        ref.read(authProvider.notifier).loginAsGuest();
                        context.go(Routes.patientHome);
                      },
                      icon: const Icon(Icons.arrow_forward_rounded, size: 16, color: AppColors.secondary),
                      label: Text(
                        isHindi ? 'अतिथि के रूप में आगे बढ़ें' : 'Continue as Guest',
                        style: const TextStyle(
                          fontFamily: 'NotoSans',
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: AppColors.secondary,
                        ),
                      ),
                    ),
                  ),
                if (_useMocks)
                  Center(
                    child: TextButton.icon(
                      onPressed: _isLoading ? null : _demoDoctorLogin,
                      icon: const Icon(Icons.medical_services_outlined,
                          size: 16, color: AppColors.primary),
                      label: Text(
                        isHindi ? 'डेमो डॉक्टर के रूप में खोलें' : 'Open demo doctor account',
                        style: const TextStyle(
                          fontFamily: 'NotoSans',
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: AppColors.primary,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
