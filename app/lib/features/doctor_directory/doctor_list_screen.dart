// AarogyaMP — Doctor List + Doctor Profile Screens (M2 — Person C)
// USE_MOCKS=true  → mockServiceProvider (unchanged from M1)
// USE_MOCKS=false → DoctorService (GET /api/doctors) + geolocator
//
// Defense-in-depth: never render contact info if !doctor.isVerified
// (server also enforces this, but we check client-side too — Reference §14)
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../core/models/doctor_model.dart';
import '../../core/providers/auth_provider.dart';
import '../../core/providers/locale_provider.dart';
import '../../core/services/doctor_service.dart';
import '../../core/services/mock_service.dart';
import '../../core/services/consultation_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/router/app_router.dart';
import '../../widgets/shared_widgets.dart';

const bool _kUseMocks = bool.fromEnvironment('USE_MOCKS', defaultValue: false);

String _firstInitial(String name) {
  final cleaned = name.replaceAll('Dr. ', '').trim();
  return cleaned.isEmpty ? '?' : cleaned.substring(0, 1).toUpperCase();
}

/// Shared live/mock consultation entry point used by both the doctor card and
/// the doctor profile screen. Keeping it in one place prevents the card from
/// drifting back to a mock-only consultation id in live mode.
Future<void> startDoctorChat({
  required BuildContext context,
  required WidgetRef ref,
  required Doctor doctor,
  void Function(bool)? onLoading,
}) async {
  if (_startingChats.contains(doctor.id)) return;
  _startingChats.add(doctor.id);
  try {
    await _startDoctorChatInner(
      context: context,
      ref: ref,
      doctor: doctor,
      onLoading: onLoading,
    );
  } finally {
    _startingChats.remove(doctor.id);
  }
}

final Set<String> _startingChats = <String>{};

Future<void> _startDoctorChatInner({
  required BuildContext context,
  required WidgetRef ref,
  required Doctor doctor,
  void Function(bool)? onLoading,
}) async {
  final auth = ref.read(authProvider);
  if (!auth.isAuthenticated) {
    context.go(Routes.login);
    return;
  }
  if (auth.role != UserRole.patient) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      const SnackBar(content: Text('Only patients can start a consultation.')),
    );
    return;
  }

  void open(String consultationId) {
    ref.read(authProvider.notifier).saveDoctorConsultation(
          doctorId: doctor.id,
          consultationId: consultationId,
          doctorName: doctor.name,
          specialty: doctor.specialty,
        );
    if (!context.mounted) return;
    context.push(
      Routes.chat.replaceAll(':consultationId', consultationId),
      extra: {'doctorName': doctor.name, 'doctorId': doctor.id},
    );
  }

  if (_kUseMocks) {
    open('mock-consult-${doctor.id}');
    return;
  }

  // A new assessment should go into a new thread, not an older one that is
  // already linked to a different symptom report.
  final hasNewAssessment = auth.lastSymptomReportId != null;
  final existing =
      ref.read(authProvider.notifier).getConsultationIdForDoctor(doctor.id);
  if (!hasNewAssessment && existing != null && existing.isNotEmpty) {
    ref.read(authProvider.notifier).setLastConsultation(
          consultationId: existing,
          doctorName: doctor.name,
        );
    open(existing);
    return;
  }

  onLoading?.call(true);
  try {
    final consultationId = await ref
        .read(consultationServiceProvider)
        .createConsultation(
          doctorId: doctor.id,
          symptomReportId: auth.lastSymptomReportId,
        );
    ref.read(authProvider.notifier).setLastSymptomReportId(null);
    open(consultationId);
  } catch (e) {
    if (!context.mounted) return;
    final message = e.toString().contains('401')
        ? 'Session expired. Please log in again.'
        : e.toString().contains('403')
            ? 'This doctor is not accepting consultations yet.'
            : 'Could not start consultation. Please try again.';
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: AppColors.riskHighText,
      ),
    );
  } finally {
    onLoading?.call(false);
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Doctor List Screen
// ─────────────────────────────────────────────────────────────────────────────
class DoctorListScreen extends ConsumerStatefulWidget {
  final String? initialSpecialty;

  const DoctorListScreen({super.key, this.initialSpecialty});

  @override
  ConsumerState<DoctorListScreen> createState() => _DoctorListScreenState();
}

class _DoctorListScreenState extends ConsumerState<DoctorListScreen> {
  String? _selectedSpecialty;
  double? _selectedRadiusKm; // null = All (सभी), 5.0, 10.0, 25.0, 50.0
  late Future<List<Doctor>> _doctorsFuture;

  // Location state
  double? _lat;
  double? _lng;
  bool _locationDenied = false;
  String? _cityLabel;

  /// Manual fallback when GPS is denied/unavailable. Coordinates are city
  /// centres used only for distance sorting/filtering — not patient data.
  static const Map<String, List<double>> _cities = {
    'Bhopal': [23.2599, 77.4126],
    'Indore': [22.7196, 75.8577],
    'Jabalpur': [23.1815, 79.9864],
    'Gwalior': [26.2183, 78.1828],
    'Ujjain': [23.1765, 75.7885],
  };

  static const _useMocks = bool.fromEnvironment('USE_MOCKS', defaultValue: false);

  static const List<String> _specialties = [
    'All',
    'General Physician',
    'Cardiologist',
    'Dermatologist',
    'Pediatrician',
    'ENT Specialist',
    'Orthopedic Specialist',
    'Neurologist',
    'Gastroenterologist',
    'Urologist',
    'Endocrinologist',
    'Ophthalmologist',
    'Gynecologist / Obstetrician',
    'Mental Health Professional',
  ];

  static const List<double?> _radiusOptions = [
    null,
    5.0,
    10.0,
    25.0,
    50.0,
  ];

  @override
  void initState() {
    super.initState();
    _selectedSpecialty = widget.initialSpecialty;
    _loadDoctors();
    if (!_useMocks) {
      _initLocation();
    }
  }

  /// Try to get device location via GPS; gracefully fall back on denial or timeout.
  Future<void> _initLocation() async {
    try {
      bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        if (!mounted) return;
        setState(() {
          _locationDenied = true;
          _loadDoctors();
        });
        return;
      }

      LocationPermission permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        if (!mounted) return;
        setState(() {
          _locationDenied = true;
          _loadDoctors();
        });
        return;
      }

      final pos = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.medium,
        timeLimit: const Duration(seconds: 6),
      );
      if (!mounted) return;
      setState(() {
        _lat = pos.latitude;
        _lng = pos.longitude;
        _cityLabel = null;
        _locationDenied = false;
        _loadDoctors();
      });

      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Text('GPS स्थान प्राप्त: ${pos.latitude.toStringAsFixed(2)}°N, ${pos.longitude.toStringAsFixed(2)}°E'),
            duration: const Duration(seconds: 2),
            backgroundColor: AppColors.primary,
          ),
        );
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _locationDenied = true;
        _loadDoctors();
      });
    }
  }

  Future<void> _chooseCity() async {
    final selected = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        return SimpleDialog(
          title: const Text('Choose your city'),
          children: _cities.keys
              .map(
                (city) => SimpleDialogOption(
                  onPressed: () => Navigator.pop(dialogContext, city),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Text(city),
                  ),
                ),
              )
              .toList(),
        );
      },
    );
    if (selected == null || !mounted) return;
    final coords = _cities[selected]!;
    setState(() {
      _lat = coords[0];
      _lng = coords[1];
      _cityLabel = selected;
      _locationDenied = false;
      _loadDoctors();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text('Location set to $selected'),
          duration: const Duration(seconds: 2),
          backgroundColor: AppColors.primary,
        ),
      );
    });
  }

  void _loadDoctors() {
    final specialty = _selectedSpecialty == 'All' ? null : _selectedSpecialty;

    if (_useMocks) {
      _doctorsFuture = ref.read(mockServiceProvider).getDoctors(
            specialty: specialty,
            lat: _lat,
            lng: _lng,
            radiusKm: _selectedRadiusKm,
          );
    } else {
      _doctorsFuture = ref.read(doctorServiceProvider).getDoctors(
            specialty: specialty,
            lat: _lat,
            lng: _lng,
            radiusKm: _selectedRadiusKm,
          );
    }
  }

  @override
  Widget build(BuildContext context) {
    final isHindi = ref.watch(isHindiProvider);

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: StitchHeader(
        title: 'AarogyaMP',
        subtitle: 'Find Doctors',
        showBack: true,
        onBackTap: () {
          if (context.canPop()) {
            context.pop();
          } else {
            context.go(Routes.patientHome);
          }
        },
      ),
      body: SafeArea(
        child: Column(
          children: [
            // ── 1. Top Geo-Location & Area Card ──────────────────────────────
            Container(
              margin: const EdgeInsets.fromLTRB(16, 12, 16, 6),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.surfaceBorder),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x06000000),
                    blurRadius: 4,
                    offset: Offset(0, 1),
                  ),
                ],
              ),
              child: Column(
                children: [
                  Row(
                    children: [
                      const Icon(Icons.location_on, color: AppColors.primary, size: 22),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              isHindi ? 'वर्तमान स्थान' : 'Current Area',
                              style: const TextStyle(
                                fontFamily: 'NotoSans',
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                color: AppColors.onSurfaceVariant,
                              ),
                            ),
                            Text(
                              _lat != null && _lng != null
                                  ? (_cityLabel != null
                                      ? _cityLabel!
                                      : 'GPS: ${_lat!.toStringAsFixed(2)}°N, ${_lng!.toStringAsFixed(2)}°E')
                                  : (isHindi ? 'स्थान अनिर्धारित' : 'Location Not Set'),
                              style: const TextStyle(
                                fontFamily: 'NotoSans',
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: AppColors.onSurface,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 6),
                      // Action buttons: GPS detection + manual city fallback
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            onPressed: () => context.push(Routes.doctorMap),
                            tooltip: isHindi ? 'मानचित्र' : 'Map view',
                            icon: const Icon(Icons.map_rounded, size: 18, color: AppColors.primary),
                            visualDensity: VisualDensity.compact,
                          ),
                          IconButton(
                            onPressed: _chooseCity,
                            tooltip: isHindi ? 'शहर चुनें' : 'Choose city',
                            icon: const Icon(Icons.location_city_rounded, size: 18, color: AppColors.secondary),
                            visualDensity: VisualDensity.compact,
                          ),
                          ElevatedButton.icon(
                            onPressed: () {
                              _initLocation();
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(isHindi ? 'GPS स्थान खोजा जा रहा है...' : 'Detecting GPS location...'),
                                  duration: const Duration(seconds: 1),
                                ),
                              );
                            },
                            icon: const Icon(Icons.my_location_rounded, size: 13),
                            label: Text(isHindi ? 'जीपीएस' : 'GPS'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppColors.primary,
                              foregroundColor: Colors.white,
                              elevation: 0,
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              textStyle: const TextStyle(
                                fontFamily: 'NotoSans',
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: AppColors.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.verified_outlined, size: 14, color: AppColors.primary),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            _lat != null && _lng != null
                                ? (isHindi ? 'दूरी गणना सक्रिय' : 'Distance calculation active')
                                : (isHindi ? 'दूरी देखने के लिए जीपीएस अथवा शहर चुनें' : 'Enable GPS or choose a city to see distance'),
                            style: const TextStyle(
                              fontFamily: 'NotoSans',
                              fontSize: 11,
                              color: AppColors.onSurfaceVariant,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

            // Location denied banner (live mode only)
            if (!_useMocks && _locationDenied)
              Container(
                margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 3),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFFBEB),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: const Color(0xFFFDE68A)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.location_off_outlined, size: 15, color: Color(0xFFD97706)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'स्थान अनुपलब्ध — सभी डॉक्टर दिखाए जा रहे हैं (Showing all doctors)',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: const Color(0xFF92400E),
                              fontSize: 11,
                            ),
                      ),
                    ),
                    TextButton(
                      onPressed: _chooseCity,
                      style: TextButton.styleFrom(
                        padding: EdgeInsets.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: Text(
                          isHindi ? 'शहर चुनें' : 'Choose city',
                          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Color(0xFF059669))),
                    ),
                  ],
                ),
              ),

            // ── 2. Specialty & Distance Filter Rails ─────────────────────────
            Container(
              padding: const EdgeInsets.only(top: 2, bottom: 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Specialty Rail Header
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Flexible(
                          child: Text(
                            isHindi ? 'विशेषज्ञता' : 'Specialty',
                            style: const TextStyle(
                              fontFamily: 'NotoSans',
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: AppColors.onSurfaceVariant,
                            ),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                          decoration: BoxDecoration(
                            color: AppColors.primaryLight,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            isHindi ? '100% सत्यापित' : '100% Verified',
                            style: const TextStyle(
                              fontFamily: 'NotoSans',
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              color: AppColors.primary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 4),
                  // Specialty Chips
                  SizedBox(
                    height: 32,
                    child: ListView.separated(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      scrollDirection: Axis.horizontal,
                      itemCount: _specialties.length,
                      separatorBuilder: (_, __) => const SizedBox(width: 6),
                      itemBuilder: (context, i) {
                        final s = _specialties[i];
                        final selected = _selectedSpecialty == s ||
                            (s == 'All' && _selectedSpecialty == null);
                        final label = s == 'All'
                            ? (isHindi ? 'सभी' : 'All')
                            : s;
                        return FilterChip(
                          label: Text(label),
                          selected: selected,
                          onSelected: (_) {
                            setState(() {
                              _selectedSpecialty = s == 'All' ? null : s;
                              _loadDoctors();
                            });
                          },
                          backgroundColor: Colors.white,
                          selectedColor: AppColors.primary,
                          checkmarkColor: Colors.white,
                          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 0),
                          labelStyle: TextStyle(
                            fontFamily: 'NotoSans',
                            fontSize: 11,
                            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                            color: selected ? Colors.white : AppColors.onSurface,
                          ),
                          side: BorderSide(
                            color: selected ? AppColors.primary : AppColors.surfaceBorder,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(9999),
                          ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 6),

                  // Distance Filter Rail
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                    child: Row(
                      children: [
                        const Icon(Icons.near_me_rounded, size: 13, color: AppColors.secondary),
                        const SizedBox(width: 4),
                        Text(
                          isHindi ? 'दूरी दायरा:' : 'Distance Filter:',
                          style: const TextStyle(
                            fontFamily: 'NotoSans',
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: AppColors.onSurfaceVariant,
                          ),
                        ),
                        const Spacer(),
                        if (_selectedRadiusKm != null)
                          GestureDetector(
                            onTap: () {
                              setState(() {
                                _selectedRadiusKm = null;
                                _loadDoctors();
                              });
                            },
                            child: Text(
                              isHindi ? 'रीसेट' : 'Clear',
                              style: const TextStyle(
                                fontFamily: 'NotoSans',
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: AppColors.primary,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 4),
                  // Distance Chips
                  SizedBox(
                    height: 30,
                    child: ListView.separated(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      scrollDirection: Axis.horizontal,
                      itemCount: _radiusOptions.length,
                      separatorBuilder: (_, __) => const SizedBox(width: 6),
                      itemBuilder: (context, i) {
                        final r = _radiusOptions[i];
                        final selected = _selectedRadiusKm == r;
                        final label = r == null
                            ? (isHindi ? 'सभी' : 'All')
                            : '< ${r.toInt()} km';
                        return FilterChip(
                          label: Text(label),
                          selected: selected,
                          onSelected: (_) {
                            setState(() {
                              _selectedRadiusKm = r;
                              _loadDoctors();
                            });
                            if (r != null && _lat == null) {
                              _chooseCity();
                            }
                          },
                          backgroundColor: Colors.white,
                          selectedColor: AppColors.secondary,
                          checkmarkColor: Colors.white,
                          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 0),
                          labelStyle: TextStyle(
                            fontFamily: 'NotoSans',
                            fontSize: 11,
                            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                            color: selected ? Colors.white : AppColors.onSurface,
                          ),
                          side: BorderSide(
                            color: selected ? AppColors.secondary : AppColors.surfaceBorder,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(9999),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),

            // ── 3. Doctor List with Stitch Cards ─────────────────────────────
            Expanded(
              child: FutureBuilder<List<Doctor>>(
                future: _doctorsFuture,
                builder: (context, snap) {
                  if (snap.connectionState == ConnectionState.waiting) {
                    return const Center(
                      child: CircularProgressIndicator(color: AppColors.primary),
                    );
                  }
                  if (snap.hasError) {
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const Icon(Icons.cloud_off_rounded,
                                size: 48, color: AppColors.outlineVariant),
                            const SizedBox(height: 12),
                            Text(
                              'डॉक्टर सूची लोड नहीं हो सकी (Could not load doctors).\nCheck your connection and try again.',
                              style: Theme.of(context)
                                  .textTheme
                                  .bodyMedium
                                  ?.copyWith(
                                    color: AppColors.onSurfaceVariant,
                                  ),
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 16),
                            OutlinedButton.icon(
                              onPressed: () => setState(() => _loadDoctors()),
                              icon: const Icon(Icons.refresh_rounded),
                              label: Text(isHindi ? 'पुनः प्रयास करें' : 'Retry'),
                            ),
                          ],
                        ),
                      ),
                    );
                  }
                  final doctors = (snap.data ?? [])
                      .where((doctor) => doctor.isVerified)
                      .toList();
                  if (doctors.isEmpty) {
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const Icon(Icons.search_off_rounded,
                                size: 48, color: AppColors.outlineVariant),
                            const SizedBox(height: 12),
                            Text(
                              _selectedRadiusKm != null
                                  ? (isHindi
                                      ? 'चयनित दायरे (< ${_selectedRadiusKm!.toInt()} km) में कोई डॉक्टर नहीं मिला।'
                                      : 'No verified doctors found within ${_selectedRadiusKm!.toInt()} km.')
                                  : (_selectedSpecialty != null
                                      ? (isHindi
                                          ? 'विशेषज्ञता "$_selectedSpecialty" के लिए कोई डॉक्टर उपलब्ध नहीं है।'
                                          : 'No doctors found for "$_selectedSpecialty".')
                                      : (isHindi
                                          ? 'कोई सत्यापित डॉक्टर उपलब्ध नहीं है।'
                                          : 'No verified doctors found.')),
                              style: Theme.of(context)
                                  .textTheme
                                  .bodyMedium
                                  ?.copyWith(
                                    color: AppColors.onSurfaceVariant,
                                  ),
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 16),
                            if (_selectedRadiusKm != null || _selectedSpecialty != null)
                              ElevatedButton.icon(
                                onPressed: () {
                                  setState(() {
                                    _selectedRadiusKm = null;
                                    _selectedSpecialty = null;
                                    _loadDoctors();
                                  });
                                },
                                icon: const Icon(Icons.all_inclusive_rounded, size: 16),
                                label: Text(isHindi ? 'सभी डॉक्टर देखें' : 'Show All Doctors'),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: AppColors.primary,
                                  foregroundColor: Colors.white,
                                ),
                              ),
                            if (_lat == null) ...[
                              const SizedBox(height: 8),
                              OutlinedButton.icon(
                                onPressed: _chooseCity,
                                icon: const Icon(Icons.location_city_rounded, size: 16),
                                label: Text(isHindi ? 'शहर चुनें' : 'Choose a city'),
                              ),
                            ],
                          ],
                        ),
                      ),
                    );
                  }
                  return ListView.separated(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 80),
                    itemCount: doctors.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 12),
                    itemBuilder: (context, i) => _DoctorCard(
                      doctor: doctors[i],
                      onTap: () => context.push(
                        Routes.doctorProfile.replaceAll(':id', doctors[i].id),
                        extra: doctors[i],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: AppBottomNav(
        currentIndex: 2,
        onTap: (i) {
          if (i == 0) context.go(Routes.patientHome);
          if (i == 1) context.go(Routes.symptomVoice);
          if (i == 2) {} // already on doctorList
          if (i == 3) context.go(Routes.history);
        },
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// _DoctorCard — Stitch Screen 9 Pixel-Perfect Implementation
// ─────────────────────────────────────────────────────────────────────────────
class _DoctorCard extends ConsumerWidget {
  final Doctor doctor;
  final VoidCallback onTap;

  const _DoctorCard({required this.doctor, required this.onTap});

  String? _todayHours(Doctor doctor) {
    final availability = doctor.availability;
    if (availability == null || availability.isEmpty) return null;
    const keys = ['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'];
    final key = keys[(DateTime.now().weekday - 1).clamp(0, 6)];
    final value = availability[key]?.toString();
    return (value == null || value.isEmpty) ? null : value;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!doctor.isVerified) return const SizedBox.shrink();

    final isHindi = ref.watch(isHindiProvider);
    final isAyush = doctor.specialty.toLowerCase().contains('ayur') ||
        doctor.specialty.toLowerCase().contains('ayush');
    final accentColor = isAyush ? AppColors.tertiary : AppColors.primary;

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.surfaceBorder),
        boxShadow: const [
          BoxShadow(
            color: Color(0x08172B2A),
            blurRadius: 6,
            offset: Offset(0, 2),
          ),
        ],
      ),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header: Avatar + Name + MP-Govt Verified Badge
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CircleAvatar(
                radius: 24,
                backgroundColor: accentColor.withValues(alpha: 0.12),
                child: Text(
                  _firstInitial(doctor.name),
                  style: TextStyle(
                    fontFamily: 'NotoSans',
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: accentColor,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            doctor.name,
                            style: const TextStyle(
                              fontFamily: 'NotoSans',
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: AppColors.onSurface,
                            ),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: AppColors.primaryLight,
                            borderRadius: BorderRadius.circular(9999),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.verified, size: 12, color: AppColors.primary),
                              const SizedBox(width: 3),
                              Text(
                                isHindi ? 'सत्यापित' : 'Verified',
                                style: const TextStyle(
                                  fontFamily: 'NotoSans',
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.primaryDark,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${doctor.specialty} ${doctor.qualification != null ? "(${doctor.qualification})" : ""}',
                      style: TextStyle(
                        fontFamily: 'NotoSans',
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: accentColor,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),

          // Facility & Distance Box
          if (doctor.hospital != null || doctor.distanceKm != null)
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: AppColors.surfaceContainerLow,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  const Icon(Icons.apartment_rounded, size: 15, color: AppColors.primary),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      doctor.hospital ?? '',
                      style: const TextStyle(
                        fontFamily: 'NotoSans',
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: AppColors.onSurface,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (doctor.distanceKm != null) ...[
                    const SizedBox(width: 6),
                    Text(
                      isHindi
                          ? '${doctor.distanceKm!.toStringAsFixed(1)} km दूर'
                          : '${doctor.distanceKm!.toStringAsFixed(1)} km away',
                      style: const TextStyle(
                        fontFamily: 'NotoSans',
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: AppColors.secondary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          const SizedBox(height: 8),

          // OPD hours from the verified record (never a fabricated schedule)
          if (_todayHours(doctor) != null) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                const Icon(Icons.schedule_rounded, size: 14, color: AppColors.primary),
                const SizedBox(width: 6),
                Text(
                  isHindi ? 'आज के घंटे (सूचीबद्ध)' : 'Today (as listed)',
                  style: const TextStyle(
                    fontFamily: 'NotoSans',
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: AppColors.primary,
                  ),
                ),
                const Spacer(),
                Text(
                  _todayHours(doctor)!,
                  style: const TextStyle(
                    fontFamily: 'NotoSans',
                    fontSize: 11,
                    color: AppColors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 12),

          // Dual High-Affordance Action Buttons (Stitch Spec: 44px min height)
          Row(
            children: [
              if (doctor.phone.isNotEmpty) ...[
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: () async {
                      final uri = Uri.parse('tel:${doctor.phone}');
                      if (await canLaunchUrl(uri)) {
                        await launchUrl(uri, mode: LaunchMode.externalApplication);
                      } else {
                        if (!context.mounted) return;
                        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                          const SnackBar(content: Text('Could not open the phone dialer.')),
                        );
                      }
                    },
                    icon: const Icon(Icons.call, size: 15),
                    label: Text(isHindi ? 'कॉल करें' : 'Call'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: accentColor,
                      foregroundColor: Colors.white,
                      elevation: 0,
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      textStyle: const TextStyle(
                        fontFamily: 'NotoSans',
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: onTap,
                  icon: const Icon(Icons.assignment_ind_outlined, size: 14),
                  label: Text(isHindi ? 'प्रोफ़ाइल' : 'Profile'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.onSurface,
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    side: const BorderSide(color: AppColors.surfaceBorder),
                    textStyle: const TextStyle(
                      fontFamily: 'NotoSans',
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: () => startDoctorChat(
                    context: context,
                    ref: ref,
                    doctor: doctor,
                  ),
                  icon: const Icon(Icons.chat_bubble_outline_rounded, size: 14),
                  label: Text(isHindi ? 'चैट' : 'Chat'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    textStyle: const TextStyle(
                      fontFamily: 'NotoSans',
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Doctor Profile Screen
// ─────────────────────────────────────────────────────────────────────────────
class DoctorProfileScreen extends ConsumerStatefulWidget {
  final String doctorId;
  final Doctor? doctor;

  const DoctorProfileScreen({
    super.key,
    required this.doctorId,
    this.doctor,
  });

  @override
  ConsumerState<DoctorProfileScreen> createState() =>
      _DoctorProfileScreenState();
}

class _DoctorProfileScreenState extends ConsumerState<DoctorProfileScreen> {
  static const _useMocks = bool.fromEnvironment('USE_MOCKS', defaultValue: false);
  bool _isCreatingConsult = false;
  late Future<Doctor?> _doctorFuture;

  @override
  void initState() {
    super.initState();
    _doctorFuture = _loadDoctor();
  }

  @override
  void didUpdateWidget(covariant DoctorProfileScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.doctorId != widget.doctorId || oldWidget.doctor != widget.doctor) {
      _doctorFuture = _loadDoctor();
    }
  }

  Future<Doctor?> _loadDoctor() async {
    if (widget.doctor != null) return widget.doctor;
    if (_useMocks) {
      return ref.read(mockServiceProvider).getDoctorById(widget.doctorId);
    }
    return ref.read(doctorServiceProvider).getDoctorById(widget.doctorId);
  }

  /// In live mode: POST /api/consultations → navigate to real chat.
  /// In mock mode: navigate with mock ID.
  Future<void> _startChat(BuildContext context, Doctor doc) async {
    await startDoctorChat(
      context: context,
      ref: ref,
      doctor: doc,
      onLoading: (loading) {
        if (mounted) setState(() => _isCreatingConsult = loading);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Doctor?>(
      future: _doctorFuture,
      builder: (context, snap) {
        if (snap.connectionState == ConnectionState.waiting) {
          return const LoadingOverlay(message: 'Loading doctor profile...');
        }
        if (snap.hasError) {
          return Scaffold(
            appBar: AppBar(leading: BackButton(onPressed: () { if (context.canPop()) { context.pop(); } else { context.go(Routes.patientHome); } })),
            body: Center(child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [const Text('Could not load this doctor profile.'), const SizedBox(height: 12), OutlinedButton.icon(onPressed: () => setState(() => _doctorFuture = _loadDoctor()), icon: const Icon(Icons.refresh_rounded), label: const Text('Retry'))])),
          );
        }
        if (!snap.hasData || snap.data == null) {
          return Scaffold(
            appBar: AppBar(leading: BackButton(onPressed: () { if (context.canPop()) { context.pop(); } else { context.go(Routes.patientHome); } })),
            body: const Center(child: Text('Doctor not found.')),
          );
        }
        final doc = snap.data!;
        // Defense-in-depth: never show unverified profile
        if (!doc.isVerified) {
          return Scaffold(
            appBar: AppBar(leading: BackButton(onPressed: () { if (context.canPop()) { context.pop(); } else { context.go(Routes.patientHome); } })),
            body:
                const Center(child: Text('This doctor profile is not available.')),
          );
        }
        return _buildProfile(context, doc);
      },
    );
  }

  Widget _buildProfile(BuildContext context, Doctor doc) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: const Text('Doctor Profile'),
        leading: BackButton(onPressed: () { if (context.canPop()) { context.pop(); } else { context.go(Routes.patientHome); } }),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          child: Column(
            children: [
              // Header
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(24),
                color: AppColors.surface,
                child: Column(
                  children: [
                    Container(
                      width: 80,
                      height: 80,
                      decoration: BoxDecoration(
                        color: AppColors.primaryLight,
                        shape: BoxShape.circle,
                        border: Border.all(color: AppColors.primary, width: 2),
                      ),
                      child: Center(
                        child: Text(
                          _firstInitial(doc.name),
                          style: const TextStyle(
                            fontFamily: 'NotoSans',
                            fontSize: 30,
                            fontWeight: FontWeight.w700,
                            color: AppColors.primary,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(doc.name,
                        style: Theme.of(context).textTheme.headlineSmall),
                    const SizedBox(height: 4),
                    Text(
                      doc.specialty,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                            color: AppColors.primary,
                            fontWeight: FontWeight.w600,
                          ),
                    ),
                    if (doc.qualification != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        doc.qualification!,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: AppColors.onSurfaceVariant,
                            ),
                      ),
                    ],
                    const SizedBox(height: 10),
                    const VerifiedBadge(),
                  ],
                ),
              ),
              const Divider(height: 1),

              Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  children: [
                    // Action buttons
                    Row(
                      children: [
                        if (doc.phone.isNotEmpty) ...[
                          Expanded(
                            child: _ContactButton(
                              icon: Icons.call_rounded,
                              label: 'Call',
                              color: AppColors.primary,
                              onTap: () async {
                                final uri = Uri.parse('tel:${doc.phone}');
                                if (await canLaunchUrl(uri)) {
                                  await launchUrl(uri, mode: LaunchMode.externalApplication);
                                } else {
                                  if (!context.mounted) return;
                                  ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text('Could not open the phone dialer.')));
                                }
                              },
                            ),
                          ),
                          const SizedBox(width: 12),
                        ],
                        if (doc.email != null) ...[
                          Expanded(
                            child: _ContactButton(
                              icon: Icons.email_outlined,
                              label: 'Email',
                              color: AppColors.secondary,
                              onTap: () async {
                                final uri = Uri(scheme: 'mailto', path: doc.email, queryParameters: {'subject': 'Consultation Request via AarogyaMP', 'body': 'Hello, I would like to request a consultation via AarogyaMP. My details are available in the app.'});
                                if (await canLaunchUrl(uri)) {
                                  await launchUrl(uri, mode: LaunchMode.externalApplication);
                                } else {
                                  if (!context.mounted) return;
                                  ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                                    const SnackBar(content: Text('Could not open the email app.')),
                                  );
                                }
                              },
                            ),
                          ),
                          const SizedBox(width: 12),
                        ],
                        Expanded(
                          child: _ContactButton(
                            icon: Icons.chat_bubble_outline_rounded,
                            label: _isCreatingConsult ? '...' : 'Chat',
                            color: AppColors.tertiary,
                            isLoading: _isCreatingConsult,
                            onTap: _isCreatingConsult
                                ? () {}
                                : () => _startChat(context, doc),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),

                    if (doc.hospital != null)
                      _InfoRow(
                        icon: Icons.local_hospital_outlined,
                        label: 'Hospital',
                        value: doc.hospital!,
                      ),
                    if (doc.address != null)
                      _InfoRow(
                        icon: Icons.location_on_outlined,
                        label: 'Address',
                        value: doc.address!,
                      ),
                    if (doc.distanceKm != null)
                      _InfoRow(
                        icon: Icons.near_me_outlined,
                        label: 'Distance',
                        value:
                            '${doc.distanceKm!.toStringAsFixed(1)} km from your location',
                      ),
                    if (doc.availability != null &&
                        doc.availability!.isNotEmpty)
                      _AvailabilityCard(availability: doc.availability!),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Sub-widgets (shared between list and profile)
// ─────────────────────────────────────────────────────────────────────────────

class _ContactButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;
  final bool isLoading;

  const _ContactButton({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
    this.isLoading = false,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 14),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color.withValues(alpha: 0.3)),
        ),
        child: Column(
          children: [
            isLoading
                ? SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                        color: color, strokeWidth: 2),
                  )
                : Icon(icon, color: color, size: 26),
            const SizedBox(height: 4),
            Text(
              label,
              style: TextStyle(
                fontFamily: 'NotoSans',
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;

  const _InfoRow({required this.icon, required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: AppColors.primary),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: AppColors.onSurfaceVariant,
                      ),
                ),
                Text(value, style: Theme.of(context).textTheme.bodyMedium),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _AvailabilityCard extends StatelessWidget {
  final Map<String, dynamic> availability;

  const _AvailabilityCard({required this.availability});

  @override
  Widget build(BuildContext context) {
    final dayNames = {
      'mon': 'Mon',
      'tue': 'Tue',
      'wed': 'Wed',
      'thu': 'Thu',
      'fri': 'Fri',
      'sat': 'Sat',
      'sun': 'Sun',
    };
    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.schedule_rounded,
                  size: 16, color: AppColors.primary),
              const SizedBox(width: 8),
              Text('Availability',
                  style: Theme.of(context).textTheme.titleSmall),
            ],
          ),
          const SizedBox(height: 12),
          ...availability.entries.map(
            (e) => Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: [
                  SizedBox(
                    width: 36,
                    child: Text(
                      dayNames[e.key] ?? e.key,
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                            color: AppColors.primary,
                          ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text(e.value.toString(),
                      style: Theme.of(context).textTheme.bodySmall),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
