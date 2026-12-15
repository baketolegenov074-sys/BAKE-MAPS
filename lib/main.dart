import 'package:flutter/material.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const BakeMapsApp());
}

class BakeMapsApp extends StatelessWidget {
  const BakeMapsApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'BAKE MAPS',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF101216),
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFFF2C94C),
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
      ),
      home: const KazakhstanMapScreen(),
    );
  }
}

class KazakhstanMapScreen extends StatefulWidget {
  const KazakhstanMapScreen({super.key});

  @override
  State<KazakhstanMapScreen> createState() => _KazakhstanMapScreenState();
}

class _KazakhstanMapScreenState extends State<KazakhstanMapScreen> {
  static const String _developmentStyleUrl =
      'https://demotiles.maplibre.org/style.json';

  MapLibreMapController? _mapController;
  bool _mapLoaded = false;

  void _onMapCreated(MapLibreMapController controller) {
    _mapController = controller;
  }

  void _onStyleLoaded() {
    if (mounted) {
      setState(() => _mapLoaded = true);
    }
  }

  Future<void> _zoomIn() async {
    await _mapController?.animateCamera(CameraUpdate.zoomIn());
  }

  Future<void> _zoomOut() async {
    await _mapController?.animateCamera(CameraUpdate.zoomOut());
  }

  Future<void> _resetView() async {
    await _mapController?.animateCamera(
      CameraUpdate.newCameraPosition(
        const CameraPosition(
          target: LatLng(48.0196, 66.9237),
          zoom: 4.1,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(
        children: [
          MapLibreMap(
            styleString: _developmentStyleUrl,
            initialCameraPosition: const CameraPosition(
              target: LatLng(48.0196, 66.9237),
              zoom: 4.1,
            ),
            minMaxZoomPreference: const MinMaxZoomPreference(2, 19),
            compassEnabled: true,
            rotateGesturesEnabled: true,
            tiltGesturesEnabled: true,
            zoomGesturesEnabled: true,
            scrollGesturesEnabled: true,
            onMapCreated: _onMapCreated,
            onStyleLoadedCallback: _onStyleLoaded,
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Row(
                children: [
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: const Color(0xEE11151B),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: const Color(0x55F2C94C),
                      ),
                    ),
                    child: const Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 11,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'BAKE',
                            style: TextStyle(
                              color: Color(0xFFF2C94C),
                              fontSize: 19,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 1.4,
                            ),
                          ),
                          SizedBox(width: 7),
                          Text(
                            'MAPS',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 19,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 1.2,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const Spacer(),
                  _MapControl(
                    icon: Icons.add,
                    onPressed: _zoomIn,
                  ),
                  const SizedBox(width: 8),
                  _MapControl(
                    icon: Icons.remove,
                    onPressed: _zoomOut,
                  ),
                  const SizedBox(width: 8),
                  _MapControl(
                    icon: Icons.public,
                    onPressed: _resetView,
                  ),
                ],
              ),
            ),
          ),
          Positioned(
            left: 12,
            bottom: 12,
            child: SafeArea(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: const Color(0xDD11151B),
                  borderRadius: BorderRadius.circular(7),
                ),
                child: const Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 6,
                  ),
                  child: Text(
                    '© OpenStreetMap contributors',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (!_mapLoaded)
            const Center(
              child: CircularProgressIndicator(
                color: Color(0xFFF2C94C),
              ),
            ),
        ],
      ),
    );
  }
}

class _MapControl extends StatelessWidget {
  const _MapControl({
    required this.icon,
    required this.onPressed,
  });

  final IconData icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xEE11151B),
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onPressed,
        child: SizedBox(
          width: 44,
          height: 44,
          child: Icon(icon, color: const Color(0xFFF2C94C)),
        ),
      ),
    );
  }
}
