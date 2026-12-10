// AarogyaMP — Doctor Map Screen
// Route: /doctors/map
//
// Uses OpenStreetMap raster tiles through flutter_map (no API key), so the map
// works for an institutional operator without a Google Maps contract. Doctor
// coordinates come from verified directory records (GET /api/doctors).
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';

import '../../core/models/doctor_model.dart';
import '../../core/router/app_router.dart';
import '../../core/services/doctor_service.dart';
import '../../core/services/mock_service.dart';
import '../../core/theme/app_theme.dart';

class DoctorMapScreen extends ConsumerStatefulWidget {
  const DoctorMapScreen({super.key});

  @override
  ConsumerState<DoctorMapScreen> createState() => _DoctorMapScreenState();
}

class _DoctorMapScreenState extends ConsumerState<DoctorMapScreen> {
  static const _useMocks = bool.fromEnvironment('USE_MOCKS', defaultValue: false);
  static const _bhopal = LatLng(23.2599, 77.4126);

  final _mapController = MapController();
  LatLng _center = _bhopal;
  late Future<List<Doctor>> _doctorsFuture;
  bool _mapReady = false;
  bool _usingDemoCentre = true;

  @override
  void initState() {
    super.initState();
    _loadDoctors();
    if (!_useMocks) _initLocation();
  }

  @override
  void dispose() {
    _mapController.dispose();
    super.dispose();
  }

  void _loadDoctors() {
    _doctorsFuture = _useMocks
        ? ref.read(mockServiceProvider).getDoctors()
        : ref.read(doctorServiceProvider).getDoctors(
              lat: _center.latitude,
              lng: _center.longitude,
            );
  }

  Future<void> _initLocation() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return;
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        return;
      }
      final pos = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.medium,
        timeLimit: const Duration(seconds: 6),
      );
      if (!mounted) return;
      setState(() {
        _center = LatLng(pos.latitude, pos.longitude);
        _usingDemoCentre = false;
        _loadDoctors();
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _mapReady) _mapController.move(_center, 12);
      });
    } catch (_) {
      // Keep the Bhopal demo centre as a graceful fallback.
    }
  }

  void _showDoctor(Doctor doctor) {
    showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                doctor.name,
                style: const TextStyle(
                  fontFamily: 'NotoSans',
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF0A1F1E),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                [
                  doctor.specialty,
                  if (doctor.hospital != null) doctor.hospital!,
                  if (doctor.distanceKm != null)
                    '${doctor.distanceKm!.toStringAsFixed(1)} km away',
                ].join(' · '),
                style: const TextStyle(
                  fontFamily: 'NotoSans',
                  fontSize: 12,
                  color: AppColors.onSurfaceVariant,
                ),
              ),
              if (doctor.address != null) ...[
                const SizedBox(height: 8),
                Text(
                  doctor.address!,
                  style: const TextStyle(
                    fontFamily: 'NotoSans',
                    fontSize: 12,
                    color: AppColors.onSurface,
                  ),
                ),
              ],
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () {
                        Navigator.pop(sheetContext);
                        context.push(Routes.doctorList);
                      },
                      icon: const Icon(Icons.list_alt_rounded, size: 18),
                      label: const Text('List'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: () {
                        Navigator.pop(sheetContext);
                        context.push(
                          Routes.doctorProfile.replaceAll(':id', doctor.id),
                          extra: doctor,
                        );
                      },
                      icon: const Icon(Icons.person_rounded, size: 18),
                      label: const Text('Profile'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: const Text('Doctors Near You'),
        leading: BackButton(onPressed: () { if (context.canPop()) { context.pop(); } else { context.go(Routes.patientHome); } }),
        actions: [
          IconButton(
            tooltip: 'Recentre on my location',
            onPressed: () async {
              await _initLocation();
              if (!mounted) return;
              if (_mapReady) _mapController.move(_center, 13);
            },
            icon: const Icon(Icons.my_location_rounded),
          ),
        ],
      ),
      body: SafeArea(
        child: FutureBuilder<List<Doctor>>(
          future: _doctorsFuture,
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const Center(
                child: CircularProgressIndicator(color: AppColors.primary),
              );
            }
            if (snapshot.hasError) {
              return Center(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(Icons.cloud_off_rounded,
                        size: 44, color: AppColors.outlineVariant),
                    const SizedBox(height: 10),
                    const Text('Could not load the doctor map.'),
                    const SizedBox(height: 10),
                    OutlinedButton.icon(
                      onPressed: () => setState(_loadDoctors),
                      icon: const Icon(Icons.refresh_rounded, size: 16),
                      label: const Text('Retry'),
                    ),
                  ],
                ),
              );
            }

            final doctors = (snapshot.data ?? [])
                .where((d) =>
                    d.isVerified && d.latitude != null && d.longitude != null)
                .toList();

            return Stack(
              children: [
                FlutterMap(
                  mapController: _mapController,
                  options: MapOptions(
                    initialCenter: _center,
                    initialZoom: 12,
                    minZoom: 3,
                    maxZoom: 18,
                    onMapReady: () => _mapReady = true,
                  ),
                  children: [
                    TileLayer(
                      urlTemplate:
                          'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                      userAgentPackageName: 'com.aarogyamp.aarogyamp',
                    ),
                    MarkerLayer(
                      markers: doctors
                          .map(
                            (doctor) => Marker(
                              point: LatLng(
                                doctor.latitude!,
                                doctor.longitude!,
                              ),
                              width: 44,
                              height: 44,
                              child: GestureDetector(
                                onTap: () => _showDoctor(doctor),
                                child: const Icon(
                                  Icons.location_on_rounded,
                                  size: 40,
                                  color: AppColors.primary,
                                  shadows: [
                                    Shadow(
                                      color: Colors.black26,
                                      blurRadius: 4,
                                      offset: Offset(0, 2),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          )
                          .toList(),
                    ),
                  ],
                ),
                Positioned(
                  left: 12,
                  top: 12,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.94),
                      borderRadius: BorderRadius.circular(10),
                      boxShadow: const [
                        BoxShadow(color: Color(0x14000000), blurRadius: 6),
                      ],
                    ),
                    child: Text(
                      doctors.isEmpty
                          ? 'No mapped doctors'
                          : '${doctors.length} verified doctors${_usingDemoCentre ? ' • Bhopal demo centre' : ''}',
                      style: const TextStyle(
                        fontFamily: 'NotoSans',
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: AppColors.onSurface,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 8,
                  bottom: 6,
                  child: Container(
                    color: Colors.white.withValues(alpha: 0.7),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    child: const Text(
                      '© OpenStreetMap contributors',
                      style: TextStyle(fontSize: 9, color: Colors.black54),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
