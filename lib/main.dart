import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:geolocator/geolocator.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:path_provider/path_provider.dart';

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
  static const String _mapFileName = 'kazakhstan.pmtiles';


  static const List<List<double>> _kostanayStreetCoordinates = [
    [69.581950, 42.384500],
    [69.582172, 42.386980],
    [69.582250, 42.387850],
    [69.582600, 42.391800],
  ];

  static const double _school88Longitude = 69.580555;
  static const double _school88Latitude = 42.389204;

  static const List<Map<String, dynamic>> _shymkentNeighborhoods = [
    {'name': "Акжайык", 'aliases': ["Достык-2","мкр Достык-2"], 'lat': 42.3885, 'lon': 69.5815},
    {'name': "Акниет", 'aliases': [], 'lat': 42.398, 'lon': 69.555},
    {'name': "Актас-2", 'aliases': [], 'lat': 42.368, 'lon': 69.512},
    {'name': "Алтынтобе", 'aliases': [], 'lat': 42.405, 'lon': 69.535},
    {'name': "Асар-2", 'aliases': [], 'lat': 42.4065, 'lon': 69.591},
    {'name': "Бозарык-2", 'aliases': [], 'lat': 42.412, 'lon': 69.618},
    {'name': "Бозарык-3", 'aliases': [], 'lat': 42.418, 'lon': 69.625},
    {'name': "Достык-1", 'aliases': ["Достык"], 'lat': 42.374, 'lon': 69.569},
    {'name': "Жайлау", 'aliases': [], 'lat': 42.385, 'lon': 69.538},
    {'name': "Жидели", 'aliases': [], 'lat': 42.392, 'lon': 69.528},
    {'name': "Игилик", 'aliases': [], 'lat': 42.362, 'lon': 69.525},
    {'name': "Кайтпас-1", 'aliases': [], 'lat': 42.3645, 'lon': 69.618},
    {'name': "Кайтпас-2", 'aliases': [], 'lat': 42.376, 'lon': 69.605},
    {'name': "Кокбулак", 'aliases': [], 'lat': 42.415, 'lon': 69.52},
    {'name': "Кызылжар", 'aliases': [], 'lat': 42.365, 'lon': 69.545},
    {'name': "Новый Турлан", 'aliases': ["Турлан"], 'lat': 42.356, 'lon': 69.558},
    {'name': "Ынтымак", 'aliases': [], 'lat': 42.372, 'lon': 69.542},
    {'name': "Ынтымак-2", 'aliases': [], 'lat': 42.379, 'lon': 69.532},
    {'name': "Солтустик-Батыс", 'aliases': ["Северо-Запад"], 'lat': 42.352, 'lon': 69.575},
    {'name': "Малый Самал", 'aliases': ["мини-Самал"], 'lat': 42.345, 'lon': 69.585},
    {'name': "Коргасын-1", 'aliases': [], 'lat': 42.318, 'lon': 69.552},
    {'name': "Коргасын-2", 'aliases': [], 'lat': 42.321, 'lon': 69.548},
    {'name': "112-й квартал", 'aliases': [], 'lat': 42.332, 'lon': 69.565},
    {'name': "Айколь", 'aliases': [], 'lat': 42.295, 'lon': 69.535},
    {'name': "Аргымак", 'aliases': [], 'lat': 42.312, 'lon': 69.518},
    {'name': "Жанаталап", 'aliases': [], 'lat': 42.288, 'lon': 69.522},
    {'name': "Курсай", 'aliases': [], 'lat': 42.298, 'lon': 69.548},
    {'name': "Нурсат-1", 'aliases': [], 'lat': 42.3685, 'lon': 69.632},
    {'name': "Нурсат-2", 'aliases': [], 'lat': 42.3745, 'lon': 69.638},
    {'name': "Нурсат-3", 'aliases': [], 'lat': 42.379, 'lon': 69.643},
    {'name': "Нуртас", 'aliases': [], 'lat': 42.382, 'lon': 69.622},
    {'name': "Туран-2", 'aliases': [], 'lat': 42.392, 'lon': 69.612},
    {'name': "Шымсити", 'aliases': ["Shymkent City"], 'lat': 42.396, 'lon': 69.602},
    {'name': "Азат", 'aliases': [], 'lat': 42.358, 'lon': 69.685},
    {'name': "Кайнарбулак", 'aliases': ["Кайнар-Булак"], 'lat': 42.385, 'lon': 69.695},
    {'name': "Кызылсай", 'aliases': [], 'lat': 42.365, 'lon': 69.715},
    {'name': "Мартобе", 'aliases': [], 'lat': 42.395, 'lon': 69.725},
    {'name': "Орманшы", 'aliases': [], 'lat': 42.348, 'lon': 69.675},
    {'name': "Отемис", 'aliases': [], 'lat': 42.372, 'lon': 69.735},
    {'name': "Тажирибе бекети", 'aliases': ["Опытная станция"], 'lat': 42.342, 'lon': 69.665},
    {'name': "Таскен", 'aliases': [], 'lat': 42.388, 'lon': 69.678},
    {'name': "Тассай", 'aliases': [], 'lat': 42.338, 'lon': 69.682},
    {'name': "Шапырашты", 'aliases': [], 'lat': 42.355, 'lon': 69.705},
    {'name': "Улагат", 'aliases': ["Пахтакор"], 'lat': 42.326, 'lon': 69.648},
    {'name': "Шапагат", 'aliases': [], 'lat': 42.319, 'lon': 69.655},
    {'name': "Абдулабад", 'aliases': [], 'lat': 42.292, 'lon': 69.675},
    {'name': "Бадам-1", 'aliases': [], 'lat': 42.278, 'lon': 69.655},
    {'name': "Бадам-2", 'aliases': [], 'lat': 42.272, 'lon': 69.668},
    {'name': "Базаркакпа", 'aliases': [], 'lat': 42.285, 'lon': 69.695},
    {'name': "Елтай", 'aliases': [], 'lat': 42.265, 'lon': 69.685},
    {'name': "Жулдыз", 'aliases': [], 'lat': 42.275, 'lon': 69.635},
    {'name': "Карабастау", 'aliases': [], 'lat': 42.268, 'lon': 69.648},
    {'name': "Каратобе", 'aliases': [], 'lat': 42.258, 'lon': 69.662},
    {'name': "Коксай-1", 'aliases': [], 'lat': 42.295, 'lon': 69.642},
    {'name': "Коксай-2", 'aliases': [], 'lat': 42.291, 'lon': 69.635},
    {'name': "Маятас", 'aliases': [], 'lat': 42.262, 'lon': 69.625},
    {'name': "Онтустик", 'aliases': ["Южный"], 'lat': 42.282, 'lon': 69.618},
    {'name': "Оркен", 'aliases': [], 'lat': 42.302, 'lon': 69.665},
    {'name': "Тогыс", 'aliases': [], 'lat': 42.252, 'lon': 69.695},
    {'name': "Турдыабад", 'aliases': [], 'lat': 42.288, 'lon': 69.712},
    {'name': "Бекжан", 'aliases': [], 'lat': 42.308, 'lon': 69.575},
    {'name': "Забадам", 'aliases': [], 'lat': 42.292, 'lon': 69.588},
    {'name': "Катынкопр", 'aliases': [], 'lat': 42.296, 'lon': 69.568},
    {'name': "Кошкарата", 'aliases': [], 'lat': 42.305, 'lon': 69.592},
    {'name': "Сауле", 'aliases': [], 'lat': 42.284, 'lon': 69.562},
    {'name': "Текесу", 'aliases': [], 'lat': 42.275, 'lon': 69.578},
    {'name': "Терискей", 'aliases': [], 'lat': 42.312, 'lon': 69.605},
    {'name': "Тулпар", 'aliases': [], 'lat': 42.298, 'lon': 69.612},
    {'name': "Шанырак", 'aliases': [], 'lat': 42.286, 'lon': 69.602},
  ];

  String _normalizeLocalQuery(String value) => value
      .toLowerCase()
      .replaceAll('ё', 'е')
      .replaceAll('№', ' ')
      .replaceAll(RegExp(r'[^а-яa-z0-9/]+'), ' ')
      .trim()
      .replaceAll(RegExp(r'\s+'), ' ');

  String _normalizeMicrodistrictQuery(String value) {
    final normalized = _normalizeLocalQuery(value);
    // Rewrite only explicit microdistrict queries, never ordinary numbers.
    final match = RegExp(r'^(?:мкр\\s*)?(\\d{1,2})\\s*(?:-й|-ый|-ой|-ші)?\\s*(?:мкр|микрорайон|шағын ауданы?)$').firstMatch(normalized);
    if (match == null) return value.trim();
    return '${match.group(1)}-й микрорайон';
  }
  List<Map<String, dynamic>> _localAddressResults(String query) {
    final normalized = _normalizeLocalQuery(query);
    final results = <Map<String, dynamic>>[];
    final queryKey = normalized.replaceAll(' ', '');
    for (final item in _shymkentNeighborhoods) {
      final names = <String>[item['name'] as String, ...(item['aliases'] as List<String>)];
      if (names.any((name) => _normalizeLocalQuery(name).replaceAll(' ', '') == queryKey)) {
        results.add({
          'type': 'Feature',
          'properties': {'name': item['name'], 'aliases': item['aliases'], 'district': 'Шымкент', 'city': 'Шымкент', 'local': true},
          'geometry': {'type': 'Point', 'coordinates': [item['lon'], item['lat']]},
        });
      }
    }
    return results;
  }

  MapLibreMapController? _mapController;
  String _styleString = _developmentStyleUrl;
  bool _mapLoaded = false;
  bool _isImporting = false;
  bool _hasLocalMap = false;
  bool _isNight = false;
  String? _dayStyleString;
  final TextEditingController _searchController = TextEditingController();
  List<Map<String, dynamic>> _addressResults = [];
  bool _isSearchingAddress = false;
  Position? _currentPosition;
  StreamSubscription<Position>? _positionSubscription;
  bool _hasCenteredOnLocation = false;
  double _currentZoom = 4.1;
  bool _isGettingLocation = false;
  LatLng? _selectedPoint;
  String _selectedAddress = '';
  double? _routeDistanceKm;
  double? _routeDurationMinutes;
  bool _isResolvingPoint = false;
  bool _isBuildingRoute = false;


  double _distanceToFeature(Map<String, dynamic> feature) {
    final coordinates = (feature['geometry'] as Map<String, dynamic>)['coordinates'] as List<dynamic>;
    final longitude = (coordinates[0] as num).toDouble();
    final latitude = (coordinates[1] as num).toDouble();
    final position = _currentPosition;
    if (position == null) return double.infinity;
    const earthRadius = 6371000.0;
    final dLat = (latitude - position.latitude) * math.pi / 180;
    final dLon = (longitude - position.longitude) * math.pi / 180;
    final lat1 = position.latitude * math.pi / 180;
    final lat2 = latitude * math.pi / 180;
    final a = math.pow(math.sin(dLat / 2), 2) +
        math.cos(lat1) * math.cos(lat2) * math.pow(math.sin(dLon / 2), 2);
    return earthRadius * 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
  }

  String _formatDistance(double meters) {
    if (!meters.isFinite) return '';
    if (meters < 1000) return '${meters.round()} м';
    return '${(meters / 1000).toStringAsFixed(1)} км';
  }

  Future<void> _initializeLocation() async {
    if (_isGettingLocation) return;
    _isGettingLocation = true;
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        if (mounted) _showMessage('Включите GPS, чтобы показывать ваше местоположение.');
        return;
      }
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        if (mounted) _showMessage('Разрешите BAKE MAPS доступ к местоположению.');
        return;
      }
      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 20),
        ),
      );
      await _updateUserPosition(position);
      await _positionSubscription?.cancel();
      _positionSubscription = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 10,
        ),
      ).listen(_updateUserPosition);
    } catch (error) {
      if (mounted) _showMessage('Не удалось определить GPS: $error');
    } finally {
      _isGettingLocation = false;
    }
  }

  Future<void> _updateUserPosition(Position position) async {
    if (!mounted) return;
    setState(() => _currentPosition = position);
    if (!_hasCenteredOnLocation && _mapLoaded) {
      _hasCenteredOnLocation = true;
      await _mapController?.animateCamera(
        CameraUpdate.newCameraPosition(
          CameraPosition(target: LatLng(position.latitude, position.longitude), zoom: 15),
        ),
      );
    }
    await _drawUserLocation();
  }

  Future<void> _drawUserLocation() async {
    final controller = _mapController;
    final position = _currentPosition;
    if (controller == null || !_mapLoaded) return;
    final metersPerPixel = position == null ? 1.0 : 156543.03392 * math.cos(position.latitude * math.pi / 180) / math.pow(2, _currentZoom);
    final accuracyPixels = position == null ? 0.0 : (position.accuracy / metersPerPixel).clamp(12.0, 140.0).toDouble();
    try {
      await controller.clearCircles();
      final circles = <CircleOptions>[];
      if (position != null) {
        circles.addAll([
          CircleOptions(
            geometry: LatLng(position.latitude, position.longitude),
            circleRadius: accuracyPixels, circleColor: '#4285F4',
            circleOpacity: 0.16, circleStrokeColor: '#4285F4',
            circleStrokeOpacity: 0.35, circleStrokeWidth: 1,
          ),
          CircleOptions(
            geometry: LatLng(position.latitude, position.longitude),
            circleRadius: 8, circleColor: '#2878F0', circleOpacity: 1,
            circleStrokeColor: '#FFFFFF', circleStrokeWidth: 2.5,
          ),
        ]);
      }
      if (_selectedPoint != null) {
        circles.add(CircleOptions(
          geometry: _selectedPoint!, circleRadius: 11, circleColor: '#F2C94C',
          circleOpacity: 1, circleStrokeColor: '#11151B', circleStrokeWidth: 3,
        ));
      }
      if (circles.isNotEmpty) await controller.addCircles(circles);
    } catch (_) {}
  }

  Future<void> _goToMyLocation() async {
    if (_currentPosition == null) {
      await _initializeLocation();
      return;
    }
    await _mapController?.animateCamera(
      CameraUpdate.newCameraPosition(
        CameraPosition(
          target: LatLng(_currentPosition!.latitude, _currentPosition!.longitude),
          zoom: 16,
        ),
      ),
    );
  }

  Future<void> _searchAddress() async {
    final query = _searchController.text.trim();
    if (query.length < 3 || _isSearchingAddress) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final localResults = _localAddressResults(query);
    final photonQuery = _normalizeMicrodistrictQuery(query);
    setState(() {
      _isSearchingAddress = true;
      _addressResults = localResults;
    });
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
    try {
      var merged = <Map<String, dynamic>>[...localResults];
      var photonResultsWereEmpty = true;
      try {
        final uri = Uri.https('photon.komoot.io', '/api/', {
          'q': photonQuery,
          'bbox': '46.4,40.5,87.3,55.5',
          'limit': '50',
          if (_currentPosition != null) 'lat': _currentPosition!.latitude.toString(),
          if (_currentPosition != null) 'lon': _currentPosition!.longitude.toString(),
          if (_currentPosition != null) 'zoom': '16',
        });
        final request = await client.getUrl(uri);
        request.headers.set(HttpHeaders.userAgentHeader, 'BAKE-MAPS/0.2 (address search)');
        request.headers.set(HttpHeaders.acceptLanguageHeader, 'ru,kk,en;q=0.8');
        final response = await request.close().timeout(const Duration(seconds: 15));
        final body = await response.transform(utf8.decoder).join();
        if (response.statusCode != HttpStatus.ok) {
          throw HttpException('Photon HTTP ${response.statusCode}');
        }
        final decoded = jsonDecode(body) as Map<String, dynamic>;
        final features = decoded['features'] as List<dynamic>? ?? [];
        final photonResults = features.whereType<Map<String, dynamic>>().where((feature) {
          final geometry = feature['geometry'];
          final coordinates = geometry is Map ? geometry['coordinates'] : null;
          if (coordinates is! List || coordinates.length < 2 ||
              coordinates[0] is! num || coordinates[1] is! num) {
            return false;
          }
          final lon = (coordinates[0] as num).toDouble();
          final lat = (coordinates[1] as num).toDouble();
          return lon >= 46.4 && lon <= 87.3 && lat >= 40.5 && lat <= 55.5;
        }).toList();
        photonResultsWereEmpty = photonResults.isEmpty;
        photonResults.sort((a, b) => _distanceToFeature(a).compareTo(_distanceToFeature(b)));
        for (final feature in photonResults) {
          final coords = (feature['geometry'] as Map<String, dynamic>)['coordinates'] as List<dynamic>;
          final photonProperties = feature['properties'] as Map<String, dynamic>? ?? {};
          final photonName = _normalizeLocalQuery(photonProperties['name']?.toString() ?? '').replaceAll(' ', '');
          final duplicate = merged.any((item) {
            final existing = (item['geometry'] as Map<String, dynamic>)['coordinates'] as List<dynamic>;
            final existingProperties = item['properties'] as Map<String, dynamic>? ?? {};
            final existingNames = <String>[
              existingProperties['name']?.toString() ?? '',
              ...((existingProperties['aliases'] as List?)?.map((value) => value.toString()) ?? const <String>[]),
            ];
            final sameName = photonName.isNotEmpty && existingNames.any(
              (name) => _normalizeLocalQuery(name).replaceAll(' ', '') == photonName,
            );
            final sameCoordinates =
                (existing[0] as num).toDouble() == (coords[0] as num).toDouble() &&
                (existing[1] as num).toDouble() == (coords[1] as num).toDouble();
            return sameName || sameCoordinates;
          });
          if (!duplicate) merged.add(feature);
        }
      } catch (_) {
        // Try Nominatim if Photon is unavailable.
      }

      if (photonResultsWereEmpty) {
        final uri = Uri.https('nominatim.openstreetmap.org', '/search', {
          'q': query,
          'format': 'jsonv2',
          'addressdetails': '1',
          'countrycodes': 'kz',
          'limit': '30',
          'accept-language': 'ru,kk,en',
          'viewbox': '46.4,55.5,87.3,40.5',
          'bounded': '1',
        });
        final request = await client.getUrl(uri);
        request.headers.set(HttpHeaders.userAgentHeader, 'BAKE-MAPS/0.2 (address search)');
        request.headers.set(HttpHeaders.acceptLanguageHeader, 'ru,kk,en;q=0.8');
        final response = await request.close().timeout(const Duration(seconds: 20));
        final body = await response.transform(utf8.decoder).join();
        if (response.statusCode != HttpStatus.ok) {
          throw HttpException('Nominatim HTTP ${response.statusCode}');
        }
        final decoded = jsonDecode(body) as List<dynamic>;
        for (final item in decoded.whereType<Map<String, dynamic>>()) {
          final lat = double.tryParse(item['lat']?.toString() ?? '');
          final lon = double.tryParse(item['lon']?.toString() ?? '');
          if (lat == null || lon == null) continue;
          final address = item['address'] as Map<String, dynamic>? ?? {};
          final displayName = item['name']?.toString() ??
              address['neighbourhood']?.toString() ??
              address['suburb']?.toString() ??
              item['display_name']?.toString() ?? query;
          merged.add({
            'type': 'Feature',
            'properties': {
              'name': displayName,
              'street': address['road']?.toString(),
              'housenumber': address['house_number']?.toString(),
              'district': address['neighbourhood']?.toString() ?? address['suburb']?.toString(),
              'city': address['city']?.toString() ?? address['town']?.toString() ?? address['village']?.toString(),
              'local': false,
              'source': 'Nominatim',
            },
            'geometry': {'type': 'Point', 'coordinates': [lon, lat]},
          });
        }
      }
      if (!mounted) return;
      merged.sort((a, b) => _distanceToFeature(a).compareTo(_distanceToFeature(b)));
      setState(() => _addressResults = merged.take(30).toList());
      if (merged.isEmpty) _showMessage('Адрес не найден. Уточните улицу и номер дома.');
    } catch (error) {
      if (mounted) {
        setState(() => _addressResults = localResults);
        if (localResults.isEmpty) _showMessage('Поиск адреса недоступен: $error');
      }
    } finally {
      client.close(force: true);
      if (mounted) setState(() => _isSearchingAddress = false);
    }
  }

  String _addressLabel(Map<String, dynamic> feature) {
    final p = feature['properties'] as Map<String, dynamic>? ?? {};
    final parts = [
      p['name'],
      p['housenumber'],
      p['street'],
      p['district'],
      p['city'] ?? p['locality'],
      p['state'],
    ].where((value) => value != null && value.toString().trim().isNotEmpty)
        .map((value) => value.toString().trim()).toList();
    return parts.toSet().join(', ');
  }


  Future<void> _handleMapTap(LatLng coordinates) async => _showSelectedPoint(coordinates);

  Future<void> _showSelectedPoint(LatLng point, {String? address}) async {
    if (!mounted) return;
    setState(() {
      _selectedPoint = point;
      _selectedAddress = address ?? 'Определяем адрес…';
      _routeDistanceKm = null;
      _routeDurationMinutes = null;
      _isResolvingPoint = address == null;
    });
    await _mapController?.animateCamera(
      CameraUpdate.newCameraPosition(CameraPosition(target: point, zoom: 17)),
    );
    await _drawUserLocation();
    if (address != null) return;
    final client = HttpClient();
    try {
      final uri = Uri.https('photon.komoot.io', '/reverse/', {
        'lat': point.latitude.toString(), 'lon': point.longitude.toString(), 'lang': 'ru',
      });
      final request = await client.getUrl(uri);
      request.headers.set(HttpHeaders.userAgentHeader, 'BAKE-MAPS/1.0');
      final response = await request.close();
      final data = jsonDecode(await response.transform(utf8.decoder).join()) as Map<String, dynamic>;
      final features = data['features'] as List<dynamic>? ?? [];
      final feature = features.isEmpty ? null : features.first as Map<String, dynamic>;
      final label = feature == null ? 'Точка на карте' : _addressLabel(feature);
      if (!mounted) return;
      setState(() {
        _selectedAddress = label.isEmpty ? 'Точка на карте' : label;
        _isResolvingPoint = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _selectedAddress = 'Адрес не найден; координаты точки сохранены';
          _isResolvingPoint = false;
        });
      }
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _buildRoute() async {
    final destination = _selectedPoint;
    if (destination == null || _isBuildingRoute) return;
    if (_currentPosition == null) await _initializeLocation();
    final origin = _currentPosition;
    if (origin == null) {
      _showMessage('Для построения маршрута включите GPS.');
      return;
    }
    setState(() { _isBuildingRoute = true; _routeDistanceKm = null; _routeDurationMinutes = null; });
    final client = HttpClient();
    try {
      final uri = Uri.parse(
        'https://router.project-osrm.org/route/v1/driving/'
        '${origin.longitude},${origin.latitude};'
        '${destination.longitude},${destination.latitude}'
        '?overview=full&geometries=geojson&steps=false',
      );
      final request = await client.getUrl(uri);
      request.headers.set(HttpHeaders.userAgentHeader, 'BAKE-MAPS/1.0');
      final response = await request.close();
      final data = jsonDecode(await response.transform(utf8.decoder).join()) as Map<String, dynamic>;
      final routes = data['routes'] as List<dynamic>? ?? [];
      if (routes.isEmpty) throw Exception('Маршрут не найден');
      final route = routes.first as Map<String, dynamic>;
      final coords = (route['geometry'] as Map<String, dynamic>)['coordinates'] as List<dynamic>;
      final points = coords.map((v) {
        final pair = v as List<dynamic>;
        return LatLng((pair[1] as num).toDouble(), (pair[0] as num).toDouble());
      }).toList();
      await _mapController?.clearLines();
      if (points.length > 1) {
        await _mapController?.addLines([
          LineOptions(geometry: points, lineColor: '#092C68', lineWidth: 9, lineOpacity: 0.95),
          LineOptions(geometry: points, lineColor: '#258BFF', lineWidth: 5, lineOpacity: 1),
        ]);
      }
      if (!mounted) return;
      setState(() {
        _routeDistanceKm = (route['distance'] as num).toDouble() / 1000;
        _routeDurationMinutes = (route['duration'] as num).toDouble() / 60;
      });
    } catch (error) {
      if (mounted) _showMessage('Не удалось построить маршрут: $error');
    } finally {
      client.close(force: true);
      if (mounted) setState(() => _isBuildingRoute = false);
    }
  }

  Future<void> _closeSelectedPoint() async {
    await _mapController?.clearLines();
    if (mounted) {
      setState(() {
        _selectedPoint = null;
        _selectedAddress = '';
        _routeDistanceKm = null;
        _routeDurationMinutes = null;
        _isResolvingPoint = false;
        _isBuildingRoute = false;
      });
    }
    await _drawUserLocation();
  }

  String _routeSummary() {
    final distance = _routeDistanceKm;
    final minutes = _routeDurationMinutes;
    if (distance != null && minutes != null) {
      return '${distance.toStringAsFixed(1)} км · ${minutes.round()} мин';
    }
    final pos = _currentPosition;
    final point = _selectedPoint;
    if (pos == null || point == null) return 'GPS недоступен';
    return 'До вас: ${_formatDistance(Geolocator.distanceBetween(
      pos.latitude, pos.longitude, point.latitude, point.longitude,
    ))}';
  }

  Future<void> _selectAddress(Map<String, dynamic> feature) async {
    final coordinates = (feature['geometry'] as Map<String, dynamic>)['coordinates'] as List<dynamic>;
    final longitude = (coordinates[0] as num).toDouble();
    final latitude = (coordinates[1] as num).toDouble();
    if (!mounted) return;
    setState(() {
      _searchController.text = _addressLabel(feature);
      _addressResults = [];
    });
    await _showSelectedPoint(LatLng(latitude, longitude), address: _addressLabel(feature));
  }

  void _onMapCreated(MapLibreMapController controller) {
    _mapController = controller;
  }

  Future<void> _onStyleLoaded() async {
    await _registerBusStopImage();
    if (mounted) {
      setState(() => _mapLoaded = true);
      final position = _currentPosition;
      if (position != null && !_hasCenteredOnLocation) {
        _hasCenteredOnLocation = true;
        await _mapController?.animateCamera(
          CameraUpdate.newCameraPosition(
            CameraPosition(
              target: LatLng(position.latitude, position.longitude),
              zoom: 15,
            ),
          ),
        );
      }
      await _drawUserLocation();
    }
  }

  Future<void> _registerBusStopImage() async {
    final controller = _mapController;
    if (controller == null) return;

    const size = 28.0;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    const bounds = ui.Rect.fromLTWH(0, 0, size, size);

    final bluePaint = ui.Paint()..color = const ui.Color(0xFF1565C0);
    final whitePaint = ui.Paint()
      ..color = const ui.Color(0xFFFFFFFF)
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..strokeCap = ui.StrokeCap.round
      ..strokeJoin = ui.StrokeJoin.round;

    canvas.drawRRect(
      ui.RRect.fromRectAndRadius(bounds.deflate(1), const ui.Radius.circular(6)),
      bluePaint,
    );
    canvas.drawRRect(
      ui.RRect.fromRectAndRadius(bounds.deflate(1.5), const ui.Radius.circular(6)),
      whitePaint,
    );

    final shelter = ui.Path()
      ..moveTo(6.5, 11)
      ..lineTo(21.5, 11)
      ..lineTo(19.5, 7)
      ..lineTo(8.5, 7)
      ..close()
      ..moveTo(8, 11)
      ..lineTo(8, 22)
      ..moveTo(20, 11)
      ..lineTo(20, 22)
      ..moveTo(8, 17)
      ..lineTo(20, 17)
      ..moveTo(9, 19)
      ..lineTo(19, 19)
      ..moveTo(10, 19)
      ..lineTo(10, 22)
      ..moveTo(18, 19)
      ..lineTo(18, 22);
    canvas.drawPath(shelter, whitePaint);

    final picture = recorder.endRecording();
    final image = await picture.toImage(28, 28);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    picture.dispose();
    image.dispose();
    if (data == null) return;
    await controller.addImage('bake_bus_stop', data.buffer.asUint8List());
  }

  Future<void> _loadLocalMapIfPresent() async {
    try {
      final directory = await getApplicationDocumentsDirectory();
      final mapFile = File('${directory.path}/BAKE_MAPS/$_mapFileName');
      if (await mapFile.exists() && await mapFile.length() > 0) {
        await _applyLocalMap(mapFile);
      }
    } catch (_) {
      // Keep the development map available if local storage cannot be read.
    }
  }

  Future<void> _applyLocalMap(File mapFile) async {
    final styleText = await rootBundle.loadString(
      'assets/styles/bake-maps.json',
    );
    final style = jsonDecode(styleText) as Map<String, dynamic>;
    final sources = style['sources'] as Map<String, dynamic>;
    final source = sources['bake-kazakhstan'] as Map<String, dynamic>;
    source['url'] = 'pmtiles://${Uri.file(mapFile.path)}';
    try {
      final trafficText = await rootBundle.loadString(
        'data/import/osm-shymkent-traffic.geojson',
      );
      final traffic = jsonDecode(trafficText) as Map<String, dynamic>;
      final features = traffic['features'];
      if (features is List && features.isNotEmpty) {
        (sources['bake-shymkent-traffic'] as Map<String, dynamic>)['data'] = traffic;
      }
    } catch (_) {
    }
    try {
      final neighbourhoodText = await rootBundle.loadString(
        'data/import/osm-neighborhood-labels.geojson',
      );
      final neighbourhoods = jsonDecode(neighbourhoodText) as Map<String, dynamic>;
      final features = neighbourhoods['features'];
      if (features is List && features.isNotEmpty) {
        (sources['bake-neighborhood-labels'] as Map<String, dynamic>)['data'] = neighbourhoods;
      }
    } catch (_) {
    }

    final localStreetSource = sources['bake-local-street-label'] as Map<String, dynamic>?;
    if (localStreetSource != null) {
      localStreetSource['data'] = {
        'type': 'FeatureCollection',
        'features': [{
          'type': 'Feature',
          'properties': {'name': 'ул. Костанай'},
          'geometry': {
            'type': 'LineString',
            'coordinates': _kostanayStreetCoordinates,
          },
        }],
      };
    }
    final styleLayers = style['layers'] as List<dynamic>;
    Map<String, dynamic>? streetLayer;
    for (final layer in styleLayers.whereType<Map<String, dynamic>>()) {
      if (layer['id'] == 'bake-local-street-label') {
        streetLayer = layer;
        break;
      }
    }
    if (streetLayer != null) {
      final layout = streetLayer['layout'] as Map<String, dynamic>;
      layout['symbol-placement'] = 'line';
      layout['text-rotation-alignment'] = 'map';
      layout['text-field'] = ['get', 'name'];
      layout['text-font'] = ['Open Sans Regular'];
      layout['text-size'] = ['interpolate', ['linear'], ['zoom'], 11, 9, 15, 12, 17, 13];
      layout['text-max-angle'] = 30;
      layout['text-padding'] = 2;
      layout.remove('text-anchor');
      layout.remove('text-allow-overlap');
      layout.remove('text-ignore-placement');
      final paint = streetLayer['paint'] as Map<String, dynamic>;
      paint['text-color'] = '#514B68';
      paint['text-halo-color'] = '#F8FAFC';
      paint['text-halo-width'] = 1.5;
    }

    sources['bake-school-88'] = {
      'type': 'geojson',
      'data': {
        'type': 'FeatureCollection',
        'features': [{
          'type': 'Feature',
          'properties': {'name': 'Школа № 88'},
          'geometry': {
            'type': 'Point',
            'coordinates': [_school88Longitude, _school88Latitude],
          },
        }],
      },
    };
    styleLayers.add({
      'id': 'bake-school-88-label',
      'type': 'symbol',
      'source': 'bake-school-88',
      'minzoom': 13,
      'layout': {
        'symbol-placement': 'point',
        'text-field': ['get', 'name'],
        'text-font': ['Open Sans Regular'],
        'text-size': ['interpolate', ['linear'], ['zoom'], 13, 10, 17, 14],
        'text-anchor': 'top',
        'text-offset': [0, 0.55],
        'text-max-width': 12,
        'text-optional': true,
      },
      'paint': {
        'text-color': '#76551F',
        'text-halo-color': '#FFF9E9',
        'text-halo-width': 1.8,
      },
    });

    if (!mounted) return;
    setState(() {
      _styleString = jsonEncode(style);
      _dayStyleString = _styleString;
      _hasLocalMap = true;
      _mapLoaded = false;
    });
  }

  Future<void> _importMap() async {
    if (_isImporting) return;

    final selectedFiles = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['pmtiles'],
    );
    if (selectedFiles.isEmpty) return;

    final selectedPath = selectedFiles.first.path;
    if (selectedPath == null) {
      _showMessage('Не удалось открыть выбранный файл.');
      return;
    }

    setState(() => _isImporting = true);
    try {
      final source = File(selectedPath);
      if (!await source.exists()) {
        throw const FileSystemException('Файл не найден.');
      }

      final handle = await source.open();
      final magic = await handle.read(7);
      await handle.close();
      if (ascii.decode(magic, allowInvalid: true) != 'PMTiles') {
        throw const FormatException(
          'Это не PMTiles. Сначала распакуйте ZIP-архив.',
        );
      }

      final directory = await getApplicationDocumentsDirectory();
      final mapDirectory = Directory('${directory.path}/BAKE_MAPS');
      await mapDirectory.create(recursive: true);
      final destination = File('${mapDirectory.path}/$_mapFileName');
      final temporaryFile = File('${destination.path}.part');
      if (await temporaryFile.exists()) {
        await temporaryFile.delete();
      }
      await source.openRead().pipe(temporaryFile.openWrite());
      if (await destination.exists()) {
        await destination.delete();
      }
      final importedFile = await temporaryFile.rename(destination.path);
      await _applyLocalMap(importedFile);
      _showMessage('Карта Казахстана подключена.');
    } catch (error) {
      _showMessage('Не удалось подключить карту: $error');
    } finally {
      if (mounted) setState(() => _isImporting = false);
    }
  }

  void _toggleTheme() { if (!_hasLocalMap || _dayStyleString == null) { _showMessage('Сначала подключите карту BAKE MAPS.'); return; } if (_isNight) { setState(() { _isNight=false; _styleString=_dayStyleString!; _mapLoaded=false; }); return; } final style=jsonDecode(_styleString) as Map<String,dynamic>; for (final item in style['layers'] as List<dynamic>) { final layer=item as Map<String,dynamic>; final p=layer['paint']; if (p is! Map<String,dynamic>) continue; final id=layer['id']; if (id=='background') p['background-color']='#171B20'; if (id=='landcover'||id=='landuse') p['fill-color']='#293036'; if (id=='water') p['fill-color']='#172E3A'; if (id=='building') p['fill-color']='#343A40'; if (id=='roads-casing') p['line-color']='#343A40'; if (id=='roads') p['line-color']=['match',['get','class'],'motorway','#D69A45','trunk','#D19A50','primary','#C98D43','secondary','#B98142','tertiary','#A87943','minor','#8D765A','service','#77736B','#77736B']; if (id=='water-labels'||id=='road-labels'||id=='place-labels'||id=='house-numbers') { p['text-color']='#F4F1E8'; p['text-halo-color']='#252B30'; } } setState(() { _isNight=true; _styleString=jsonEncode(style); _mapLoaded=false; }); }

  void _clearAddressSearch() {
    _searchController.clear();
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _addressResults = [];
      _isSearchingAddress = false;
    });
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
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
  void dispose() {
    _positionSubscription?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _loadLocalMapIfPresent();
    WidgetsBinding.instance.addPostFrameCallback((_) => _initializeLocation());
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(
        children: [
          MapLibreMap(
            key: ValueKey(_styleString),
            styleString: _styleString,
            initialCameraPosition: const CameraPosition(
              target: LatLng(48.0196, 66.9237),
              zoom: 4.1,
            ),
            minMaxZoomPreference: const MinMaxZoomPreference(2, 19),
            compassEnabled: true,
            attributionEnabled: false,
            rotateGesturesEnabled: true,
            tiltGesturesEnabled: true,
            zoomGesturesEnabled: true,
            scrollGesturesEnabled: true,
            onMapCreated: _onMapCreated,
            onStyleLoadedCallback: _onStyleLoaded,
            onCameraMove: (position) => _currentZoom = position.zoom,
            onMapClick: (point, coordinates) => _handleMapTap(coordinates),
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
                  _MapControl(icon: Icons.add, onPressed: _zoomIn),
                  const SizedBox(width: 8),
                  _MapControl(icon: Icons.remove, onPressed: _zoomOut),
                  const SizedBox(width: 8),
                  _MapControl(icon: Icons.public, onPressed: _resetView),
                  const SizedBox(width: 8),
                  _MapControl(icon: _isNight ? Icons.light_mode : Icons.dark_mode, onPressed: _toggleTheme),
                ],
              ),
            ),
          ),
          Positioned(
            left: 16,
            right: 16,
            top: 78,
            child: SafeArea(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Material(
                    color: const Color(0xF211151B),
                    borderRadius: BorderRadius.circular(14),
                    child: TextField(
                      controller: _searchController,
                      textInputAction: TextInputAction.search,
                      onSubmitted: (_) => _searchAddress(),
                      onChanged: (_) => setState(() {}),
                      style: const TextStyle(color: Colors.white),
                      decoration: InputDecoration(
                        hintText: 'Адрес, микрорайон, дом',
                        hintStyle: const TextStyle(color: Colors.white60),
                        prefixIcon: const Icon(Icons.search, color: Color(0xFFF2C94C)),
                        suffixIcon: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_searchController.text.isNotEmpty || _addressResults.isNotEmpty)
                              IconButton(
                                tooltip: 'Очистить поиск',
                                onPressed: _clearAddressSearch,
                                icon: const Icon(Icons.close, color: Colors.white70),
                              ),
                            IconButton(
                              tooltip: 'Найти адрес',
                              onPressed: _isSearchingAddress ? null : _searchAddress,
                              icon: _isSearchingAddress
                                  ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                                  : const Icon(Icons.arrow_forward, color: Color(0xFFF2C94C)),
                            ),
                          ],
                        ),
                        filled: true,
                        fillColor: Colors.transparent,
                        contentPadding: const EdgeInsets.symmetric(vertical: 14),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: const BorderSide(color: Color(0x55F2C94C)),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: const BorderSide(color: Color(0x55F2C94C)),
                        ),
                      ),
                    ),
                  ),
                  if (_addressResults.isNotEmpty)
                    Container(
                      margin: const EdgeInsets.only(top: 6),
                      constraints: const BoxConstraints(maxHeight: 280),
                      decoration: BoxDecoration(
                        color: const Color(0xF211151B),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: const Color(0x55F2C94C)),
                      ),
                      child: ListView.separated(
                        shrinkWrap: true,
                        padding: EdgeInsets.zero,
                        itemCount: _addressResults.length,
                        separatorBuilder: (_, _) => const Divider(height: 1, color: Colors.white12),
                        itemBuilder: (context, index) {
                          final feature = _addressResults[index];
                          return ListTile(
                            dense: true,
                            leading: const Icon(Icons.location_on_outlined, color: Color(0xFFF2C94C)),
                            title: Text(_addressLabel(feature), style: const TextStyle(color: Colors.white, fontSize: 14)),
                            trailing: _currentPosition == null ? null : Text(
                              _formatDistance(_distanceToFeature(feature)),
                              style: const TextStyle(color: Color(0xFFF2C94C), fontSize: 12, fontWeight: FontWeight.w700),
                            ),
                            onTap: () => _selectAddress(feature),
                          );
                        },
                      ),
                    ),
                ],
              ),
            ),
          ),
          Positioned(
            left: 12,
            bottom: 76,
            child: SafeArea(
              child: Opacity(
                opacity: 0.70,
                child: SvgPicture.asset(
                  'assets/branding/bake-maps-logo.svg',
                  width: 112,
                  height: 36,
                  fit: BoxFit.contain,
                ),
              ),
            ),
          ),
          Positioned(
            right: 12,
            bottom: 18,
            child: SafeArea(
              child: Opacity(
                opacity: 0.62,
                child: Material(
                  color: Colors.transparent,
                  shape: const CircleBorder(),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: () => showDialog<void>(
                      context: context,
                      builder: (context) => AlertDialog(
                        title: const Text('Источники карты'),
                        content: const Text(
                          '© OpenStreetMap contributors\\n© OpenMapTiles\\nДанные OSM распространяются на условиях ODbL.',
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.of(context).pop(),
                            child: const Text('Закрыть'),
                          ),
                        ],
                      ),
                    ),
                    child: const SizedBox(
                      width: 32,
                      height: 32,
                      child: Icon(
                        Icons.info_outline,
                        size: 21,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),

          if (_selectedPoint != null)
            Positioned(
              left: 16, right: 16, bottom: 16,
              child: SafeArea(
                child: Container(
                  padding: const EdgeInsets.fromLTRB(16, 12, 10, 14),
                  decoration: BoxDecoration(
                    color: const Color(0xF211151B),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: const Color(0x99F2C94C)),
                    boxShadow: const [BoxShadow(color: Colors.black45, blurRadius: 18, offset: Offset(0, 5))],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        const Icon(Icons.location_on, color: Color(0xFFF2C94C)),
                        const SizedBox(width: 8),
                        Expanded(child: Text(_selectedAddress, maxLines: 2, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 15))),
                        IconButton(tooltip: 'Закрыть', onPressed: _closeSelectedPoint,
                          icon: const Icon(Icons.close, color: Colors.white70)),
                      ]),
                      Text(_isResolvingPoint ? 'Определяем адрес…' : _routeSummary(),
                        style: const TextStyle(color: Color(0xFFF2C94C), fontSize: 13)),
                      const SizedBox(height: 10),
                      SizedBox(width: double.infinity, child: FilledButton.icon(
                        onPressed: _isBuildingRoute ? null : _buildRoute,
                        style: FilledButton.styleFrom(backgroundColor: const Color(0xFFF2C94C), foregroundColor: const Color(0xFF11151B)),
                        icon: _isBuildingRoute
                          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.directions),
                        label: Text(_isBuildingRoute ? 'Строим маршрут…' : 'Маршрут'),
                      )),
                    ],
                  ),
                ),
              ),
            ),
          if (_selectedPoint == null)
            Positioned(
            right: 18,
            bottom: 88,
            child: SafeArea(
              child: FloatingActionButton(
                heroTag: 'my-location',
                tooltip: 'Моё местоположение',
                onPressed: _isGettingLocation ? null : _goToMyLocation,
                backgroundColor: const Color(0xEE11151B),
                foregroundColor: const Color(0xFFF2C94C),
                child: _isGettingLocation
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.my_location),
              ),
            ),
          ),
          if (_selectedPoint == null)
            Positioned(
            right: 16,
            bottom: 16,
            child: SafeArea(
              child: FloatingActionButton.extended(
                heroTag: 'import-kazakhstan-map',
                onPressed: _isImporting ? null : _importMap,
                backgroundColor: const Color(0xFFF2C94C),
                foregroundColor: const Color(0xFF11151B),
                icon: _isImporting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Color(0xFF11151B),
                        ),
                      )
                    : Icon(_hasLocalMap ? Icons.check_circle : Icons.folder_open),
                label: Text(_isImporting
                    ? 'Подключение…'
                    : _hasLocalMap
                        ? 'Карта подключена'
                        : 'Подключить карту'),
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
).firstMatch(normalized);
    if (match == null) return value.trim();
    return '${match.group(1)}-й микрорайон';
  }

  List<Map<String, dynamic>> _localAddressResults(String query) {
    final normalized = _normalizeLocalQuery(query);
    final results = <Map<String, dynamic>>[];
    final queryKey = normalized.replaceAll(' ', '');
    for (final item in _shymkentNeighborhoods) {
      final names = <String>[item['name'] as String, ...(item['aliases'] as List<String>)];
      if (names.any((name) => _normalizeLocalQuery(name).replaceAll(' ', '') == queryKey)) {
        results.add({
          'type': 'Feature',
          'properties': {'name': item['name'], 'aliases': item['aliases'], 'district': 'Шымкент', 'city': 'Шымкент', 'local': true},
          'geometry': {'type': 'Point', 'coordinates': [item['lon'], item['lat']]},
        });
      }
    }
    final hasKostanay = normalized.contains('костанай') || normalized.contains('kostanay') || normalized.contains('ул костанай');
    final hasSchool88 = (normalized.contains('школ') && normalized.contains('88')) || normalized.contains('школа 88') || normalized.contains('school 88');
    if (hasKostanay) {
      final number = RegExp(r'\b(\d{1,3}(?:/\d+)?)\b').firstMatch(normalized)?.group(1);
      final coordinates = number == '283' ? [69.581677, 42.386692] : _kostanayStreetCoordinates[1];
      results.add({'type':'Feature','properties':{'name': number == '283' ? 'ул. Костанай, дом 283' : 'ул. Костанай, ${number ?? ''}, Достык-2, ж/м Акжайык','street':'ул. Костанай','housenumber':number ?? '','district':'Достык-2 / ж/м Акжайык','city':'Шымкент','local':true},'geometry':{'type':'Point','coordinates':coordinates}});
    }
    if (hasSchool88 || normalized.contains('достык 2') && normalized.contains('88')) {
      results.add({'type':'Feature','properties':{'name':'Школа № 88','street':'Достык-2, 2/1','housenumber':'2/1','district':'ж/м Акжайык','city':'Шымкент','local':true},'geometry':{'type':'Point','coordinates':[_school88Longitude,_school88Latitude]}});
    }
    return results;
  }

  MapLibreMapController? _mapController;
  String _styleString = _developmentStyleUrl;
  bool _mapLoaded = false;
  bool _isImporting = false;
  bool _hasLocalMap = false;
  bool _isNight = false;
  String? _dayStyleString;
  final TextEditingController _searchController = TextEditingController();
  List<Map<String, dynamic>> _addressResults = [];
  bool _isSearchingAddress = false;
  Position? _currentPosition;
  StreamSubscription<Position>? _positionSubscription;
  bool _hasCenteredOnLocation = false;
  double _currentZoom = 4.1;
  bool _isGettingLocation = false;
  LatLng? _selectedPoint;
  String _selectedAddress = '';
  double? _routeDistanceKm;
  double? _routeDurationMinutes;
  bool _isResolvingPoint = false;
  bool _isBuildingRoute = false;


  double _distanceToFeature(Map<String, dynamic> feature) {
    final coordinates = (feature['geometry'] as Map<String, dynamic>)['coordinates'] as List<dynamic>;
    final longitude = (coordinates[0] as num).toDouble();
    final latitude = (coordinates[1] as num).toDouble();
    final position = _currentPosition;
    if (position == null) return double.infinity;
    const earthRadius = 6371000.0;
    final dLat = (latitude - position.latitude) * math.pi / 180;
    final dLon = (longitude - position.longitude) * math.pi / 180;
    final lat1 = position.latitude * math.pi / 180;
    final lat2 = latitude * math.pi / 180;
    final a = math.pow(math.sin(dLat / 2), 2) +
        math.cos(lat1) * math.cos(lat2) * math.pow(math.sin(dLon / 2), 2);
    return earthRadius * 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
  }

  String _formatDistance(double meters) {
    if (!meters.isFinite) return '';
    if (meters < 1000) return '${meters.round()} м';
    return '${(meters / 1000).toStringAsFixed(1)} км';
  }

  Future<void> _initializeLocation() async {
    if (_isGettingLocation) return;
    _isGettingLocation = true;
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        if (mounted) _showMessage('Включите GPS, чтобы показывать ваше местоположение.');
        return;
      }
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        if (mounted) _showMessage('Разрешите BAKE MAPS доступ к местоположению.');
        return;
      }
      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 20),
        ),
      );
      await _updateUserPosition(position);
      await _positionSubscription?.cancel();
      _positionSubscription = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 10,
        ),
      ).listen(_updateUserPosition);
    } catch (error) {
      if (mounted) _showMessage('Не удалось определить GPS: $error');
    } finally {
      _isGettingLocation = false;
    }
  }

  Future<void> _updateUserPosition(Position position) async {
    if (!mounted) return;
    setState(() => _currentPosition = position);
    if (!_hasCenteredOnLocation && _mapLoaded) {
      _hasCenteredOnLocation = true;
      await _mapController?.animateCamera(
        CameraUpdate.newCameraPosition(
          CameraPosition(target: LatLng(position.latitude, position.longitude), zoom: 15),
        ),
      );
    }
    await _drawUserLocation();
  }

  Future<void> _drawUserLocation() async {
    final controller = _mapController;
    final position = _currentPosition;
    if (controller == null || !_mapLoaded) return;
    final metersPerPixel = position == null ? 1.0 : 156543.03392 * math.cos(position.latitude * math.pi / 180) / math.pow(2, _currentZoom);
    final accuracyPixels = position == null ? 0.0 : (position.accuracy / metersPerPixel).clamp(12.0, 140.0).toDouble();
    try {
      await controller.clearCircles();
      final circles = <CircleOptions>[];
      if (position != null) {
        circles.addAll([
          CircleOptions(
            geometry: LatLng(position.latitude, position.longitude),
            circleRadius: accuracyPixels, circleColor: '#4285F4',
            circleOpacity: 0.16, circleStrokeColor: '#4285F4',
            circleStrokeOpacity: 0.35, circleStrokeWidth: 1,
          ),
          CircleOptions(
            geometry: LatLng(position.latitude, position.longitude),
            circleRadius: 8, circleColor: '#2878F0', circleOpacity: 1,
            circleStrokeColor: '#FFFFFF', circleStrokeWidth: 2.5,
          ),
        ]);
      }
      if (_selectedPoint != null) {
        circles.add(CircleOptions(
          geometry: _selectedPoint!, circleRadius: 11, circleColor: '#F2C94C',
          circleOpacity: 1, circleStrokeColor: '#11151B', circleStrokeWidth: 3,
        ));
      }
      if (circles.isNotEmpty) await controller.addCircles(circles);
    } catch (_) {}
  }

  Future<void> _goToMyLocation() async {
    if (_currentPosition == null) {
      await _initializeLocation();
      return;
    }
    await _mapController?.animateCamera(
      CameraUpdate.newCameraPosition(
        CameraPosition(
          target: LatLng(_currentPosition!.latitude, _currentPosition!.longitude),
          zoom: 16,
        ),
      ),
    );
  }

  Future<void> _searchAddress() async {
    final query = _searchController.text.trim();
    if (query.length < 3 || _isSearchingAddress) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final localResults = _localAddressResults(query);
    final photonQuery = _normalizeMicrodistrictQuery(query);
    setState(() {
      _isSearchingAddress = true;
      _addressResults = localResults;
    });
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
    try {
      var merged = <Map<String, dynamic>>[...localResults];
      try {
        final uri = Uri.https('photon.komoot.io', '/api/', {
          'q': photonQuery,
          'bbox': '46.4,40.5,87.3,55.5',
          'limit': '50',
          if (_currentPosition != null) 'lat': _currentPosition!.latitude.toString(),
          if (_currentPosition != null) 'lon': _currentPosition!.longitude.toString(),
          if (_currentPosition != null) 'zoom': '16',
        });
        final request = await client.getUrl(uri);
        request.headers.set(HttpHeaders.userAgentHeader, 'BAKE-MAPS/0.2 (address search)');
        request.headers.set(HttpHeaders.acceptLanguageHeader, 'ru,kk,en;q=0.8');
        final response = await request.close().timeout(const Duration(seconds: 15));
        final body = await response.transform(utf8.decoder).join();
        if (response.statusCode != HttpStatus.ok) {
          throw HttpException('Photon HTTP ${response.statusCode}');
        }
        final decoded = jsonDecode(body) as Map<String, dynamic>;
        final features = decoded['features'] as List<dynamic>? ?? [];
        final photonResults = features.whereType<Map<String, dynamic>>().where((feature) {
          final geometry = feature['geometry'];
          final coordinates = geometry is Map ? geometry['coordinates'] : null;
          if (coordinates is! List || coordinates.length < 2 ||
              coordinates[0] is! num || coordinates[1] is! num) {
            return false;
          }
          final lon = (coordinates[0] as num).toDouble();
          final lat = (coordinates[1] as num).toDouble();
          return lon >= 46.4 && lon <= 87.3 && lat >= 40.5 && lat <= 55.5;
        }).toList();
        photonResults.sort((a, b) => _distanceToFeature(a).compareTo(_distanceToFeature(b)));
        for (final feature in photonResults) {
          final coords = (feature['geometry'] as Map<String, dynamic>)['coordinates'] as List<dynamic>;
          final photonProperties = feature['properties'] as Map<String, dynamic>? ?? {};
          final photonName = _normalizeLocalQuery(photonProperties['name']?.toString() ?? '').replaceAll(' ', '');
          final duplicate = merged.any((item) {
            final existing = (item['geometry'] as Map<String, dynamic>)['coordinates'] as List<dynamic>;
            final existingProperties = item['properties'] as Map<String, dynamic>? ?? {};
            final existingNames = <String>[
              existingProperties['name']?.toString() ?? '',
              ...((existingProperties['aliases'] as List?)?.map((value) => value.toString()) ?? const <String>[]),
            ];
            final sameName = photonName.isNotEmpty && existingNames.any(
              (name) => _normalizeLocalQuery(name).replaceAll(' ', '') == photonName,
            );
            final sameCoordinates =
                (existing[0] as num).toDouble() == (coords[0] as num).toDouble() &&
                (existing[1] as num).toDouble() == (coords[1] as num).toDouble();
            return sameName || sameCoordinates;
          });
          if (!duplicate) merged.add(feature);
        }
      } catch (_) {
        // Try Nominatim if Photon is unavailable.
      }

      if (merged.isEmpty) {
        final uri = Uri.https('nominatim.openstreetmap.org', '/search', {
          'q': query,
          'format': 'jsonv2',
          'addressdetails': '1',
          'countrycodes': 'kz',
          'limit': '30',
          'accept-language': 'ru,kk,en',
          'viewbox': '46.4,55.5,87.3,40.5',
          'bounded': '1',
        });
        final request = await client.getUrl(uri);
        request.headers.set(HttpHeaders.userAgentHeader, 'BAKE-MAPS/0.2 (address search)');
        request.headers.set(HttpHeaders.acceptLanguageHeader, 'ru,kk,en;q=0.8');
        final response = await request.close().timeout(const Duration(seconds: 20));
        final body = await response.transform(utf8.decoder).join();
        if (response.statusCode != HttpStatus.ok) {
          throw HttpException('Nominatim HTTP ${response.statusCode}');
        }
        final decoded = jsonDecode(body) as List<dynamic>;
        for (final item in decoded.whereType<Map<String, dynamic>>()) {
          final lat = double.tryParse(item['lat']?.toString() ?? '');
          final lon = double.tryParse(item['lon']?.toString() ?? '');
          if (lat == null || lon == null) continue;
          final address = item['address'] as Map<String, dynamic>? ?? {};
          final displayName = item['name']?.toString() ??
              address['neighbourhood']?.toString() ??
              address['suburb']?.toString() ??
              item['display_name']?.toString() ?? query;
          merged.add({
            'type': 'Feature',
            'properties': {
              'name': displayName,
              'street': address['road']?.toString(),
              'housenumber': address['house_number']?.toString(),
              'district': address['neighbourhood']?.toString() ?? address['suburb']?.toString(),
              'city': address['city']?.toString() ?? address['town']?.toString() ?? address['village']?.toString(),
              'local': false,
              'source': 'Nominatim',
            },
            'geometry': {'type': 'Point', 'coordinates': [lon, lat]},
          });
        }
      }
      if (!mounted) return;
      merged.sort((a, b) => _distanceToFeature(a).compareTo(_distanceToFeature(b)));
      setState(() => _addressResults = merged.take(30).toList());
      if (merged.isEmpty) _showMessage('Адрес не найден. Уточните улицу и номер дома.');
    } catch (error) {
      if (mounted) {
        setState(() => _addressResults = localResults);
        if (localResults.isEmpty) _showMessage('Поиск адреса недоступен: $error');
      }
    } finally {
      client.close(force: true);
      if (mounted) setState(() => _isSearchingAddress = false);
    }
  }

  String _addressLabel(Map<String, dynamic> feature) {
    final p = feature['properties'] as Map<String, dynamic>? ?? {};
    final parts = [
      p['name'],
      p['housenumber'],
      p['street'],
      p['district'],
      p['city'] ?? p['locality'],
      p['state'],
    ].where((value) => value != null && value.toString().trim().isNotEmpty)
        .map((value) => value.toString().trim()).toList();
    return parts.toSet().join(', ');
  }


  Future<void> _handleMapTap(LatLng coordinates) async => _showSelectedPoint(coordinates);

  Future<void> _showSelectedPoint(LatLng point, {String? address}) async {
    if (!mounted) return;
    setState(() {
      _selectedPoint = point;
      _selectedAddress = address ?? 'Определяем адрес…';
      _routeDistanceKm = null;
      _routeDurationMinutes = null;
      _isResolvingPoint = address == null;
    });
    await _mapController?.animateCamera(
      CameraUpdate.newCameraPosition(CameraPosition(target: point, zoom: 17)),
    );
    await _drawUserLocation();
    if (address != null) return;
    final client = HttpClient();
    try {
      final uri = Uri.https('photon.komoot.io', '/reverse/', {
        'lat': point.latitude.toString(), 'lon': point.longitude.toString(), 'lang': 'ru',
      });
      final request = await client.getUrl(uri);
      request.headers.set(HttpHeaders.userAgentHeader, 'BAKE-MAPS/1.0');
      final response = await request.close();
      final data = jsonDecode(await response.transform(utf8.decoder).join()) as Map<String, dynamic>;
      final features = data['features'] as List<dynamic>? ?? [];
      final feature = features.isEmpty ? null : features.first as Map<String, dynamic>;
      final label = feature == null ? 'Точка на карте' : _addressLabel(feature);
      if (!mounted) return;
      setState(() {
        _selectedAddress = label.isEmpty ? 'Точка на карте' : label;
        _isResolvingPoint = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _selectedAddress = 'Адрес не найден; координаты точки сохранены';
          _isResolvingPoint = false;
        });
      }
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _buildRoute() async {
    final destination = _selectedPoint;
    if (destination == null || _isBuildingRoute) return;
    if (_currentPosition == null) await _initializeLocation();
    final origin = _currentPosition;
    if (origin == null) {
      _showMessage('Для построения маршрута включите GPS.');
      return;
    }
    setState(() { _isBuildingRoute = true; _routeDistanceKm = null; _routeDurationMinutes = null; });
    final client = HttpClient();
    try {
      final uri = Uri.parse(
        'https://router.project-osrm.org/route/v1/driving/'
        '${origin.longitude},${origin.latitude};'
        '${destination.longitude},${destination.latitude}'
        '?overview=full&geometries=geojson&steps=false',
      );
      final request = await client.getUrl(uri);
      request.headers.set(HttpHeaders.userAgentHeader, 'BAKE-MAPS/1.0');
      final response = await request.close();
      final data = jsonDecode(await response.transform(utf8.decoder).join()) as Map<String, dynamic>;
      final routes = data['routes'] as List<dynamic>? ?? [];
      if (routes.isEmpty) throw Exception('Маршрут не найден');
      final route = routes.first as Map<String, dynamic>;
      final coords = (route['geometry'] as Map<String, dynamic>)['coordinates'] as List<dynamic>;
      final points = coords.map((v) {
        final pair = v as List<dynamic>;
        return LatLng((pair[1] as num).toDouble(), (pair[0] as num).toDouble());
      }).toList();
      await _mapController?.clearLines();
      if (points.length > 1) {
        await _mapController?.addLines([
          LineOptions(geometry: points, lineColor: '#092C68', lineWidth: 9, lineOpacity: 0.95),
          LineOptions(geometry: points, lineColor: '#258BFF', lineWidth: 5, lineOpacity: 1),
        ]);
      }
      if (!mounted) return;
      setState(() {
        _routeDistanceKm = (route['distance'] as num).toDouble() / 1000;
        _routeDurationMinutes = (route['duration'] as num).toDouble() / 60;
      });
    } catch (error) {
      if (mounted) _showMessage('Не удалось построить маршрут: $error');
    } finally {
      client.close(force: true);
      if (mounted) setState(() => _isBuildingRoute = false);
    }
  }

  Future<void> _closeSelectedPoint() async {
    await _mapController?.clearLines();
    if (mounted) {
      setState(() {
        _selectedPoint = null;
        _selectedAddress = '';
        _routeDistanceKm = null;
        _routeDurationMinutes = null;
        _isResolvingPoint = false;
        _isBuildingRoute = false;
      });
    }
    await _drawUserLocation();
  }

  String _routeSummary() {
    final distance = _routeDistanceKm;
    final minutes = _routeDurationMinutes;
    if (distance != null && minutes != null) {
      return '${distance.toStringAsFixed(1)} км · ${minutes.round()} мин';
    }
    final pos = _currentPosition;
    final point = _selectedPoint;
    if (pos == null || point == null) return 'GPS недоступен';
    return 'До вас: ${_formatDistance(Geolocator.distanceBetween(
      pos.latitude, pos.longitude, point.latitude, point.longitude,
    ))}';
  }

  Future<void> _selectAddress(Map<String, dynamic> feature) async {
    final coordinates = (feature['geometry'] as Map<String, dynamic>)['coordinates'] as List<dynamic>;
    final longitude = (coordinates[0] as num).toDouble();
    final latitude = (coordinates[1] as num).toDouble();
    if (!mounted) return;
    setState(() {
      _searchController.text = _addressLabel(feature);
      _addressResults = [];
    });
    await _showSelectedPoint(LatLng(latitude, longitude), address: _addressLabel(feature));
  }

  void _onMapCreated(MapLibreMapController controller) {
    _mapController = controller;
  }

  Future<void> _onStyleLoaded() async {
    await _registerBusStopImage();
    if (mounted) {
      setState(() => _mapLoaded = true);
      final position = _currentPosition;
      if (position != null && !_hasCenteredOnLocation) {
        _hasCenteredOnLocation = true;
        await _mapController?.animateCamera(
          CameraUpdate.newCameraPosition(
            CameraPosition(
              target: LatLng(position.latitude, position.longitude),
              zoom: 15,
            ),
          ),
        );
      }
      await _drawUserLocation();
    }
  }

  Future<void> _registerBusStopImage() async {
    final controller = _mapController;
    if (controller == null) return;

    const size = 28.0;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    const bounds = ui.Rect.fromLTWH(0, 0, size, size);

    final bluePaint = ui.Paint()..color = const ui.Color(0xFF1565C0);
    final whitePaint = ui.Paint()
      ..color = const ui.Color(0xFFFFFFFF)
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..strokeCap = ui.StrokeCap.round
      ..strokeJoin = ui.StrokeJoin.round;

    canvas.drawRRect(
      ui.RRect.fromRectAndRadius(bounds.deflate(1), const ui.Radius.circular(6)),
      bluePaint,
    );
    canvas.drawRRect(
      ui.RRect.fromRectAndRadius(bounds.deflate(1.5), const ui.Radius.circular(6)),
      whitePaint,
    );

    final shelter = ui.Path()
      ..moveTo(6.5, 11)
      ..lineTo(21.5, 11)
      ..lineTo(19.5, 7)
      ..lineTo(8.5, 7)
      ..close()
      ..moveTo(8, 11)
      ..lineTo(8, 22)
      ..moveTo(20, 11)
      ..lineTo(20, 22)
      ..moveTo(8, 17)
      ..lineTo(20, 17)
      ..moveTo(9, 19)
      ..lineTo(19, 19)
      ..moveTo(10, 19)
      ..lineTo(10, 22)
      ..moveTo(18, 19)
      ..lineTo(18, 22);
    canvas.drawPath(shelter, whitePaint);

    final picture = recorder.endRecording();
    final image = await picture.toImage(28, 28);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    picture.dispose();
    image.dispose();
    if (data == null) return;
    await controller.addImage('bake_bus_stop', data.buffer.asUint8List());
  }

  Future<void> _loadLocalMapIfPresent() async {
    try {
      final directory = await getApplicationDocumentsDirectory();
      final mapFile = File('${directory.path}/BAKE_MAPS/$_mapFileName');
      if (await mapFile.exists() && await mapFile.length() > 0) {
        await _applyLocalMap(mapFile);
      }
    } catch (_) {
      // Keep the development map available if local storage cannot be read.
    }
  }

  Future<void> _applyLocalMap(File mapFile) async {
    final styleText = await rootBundle.loadString(
      'assets/styles/bake-maps.json',
    );
    final style = jsonDecode(styleText) as Map<String, dynamic>;
    final sources = style['sources'] as Map<String, dynamic>;
    final source = sources['bake-kazakhstan'] as Map<String, dynamic>;
    source['url'] = 'pmtiles://${Uri.file(mapFile.path)}';
    try {
      final trafficText = await rootBundle.loadString(
        'data/import/osm-shymkent-traffic.geojson',
      );
      final traffic = jsonDecode(trafficText) as Map<String, dynamic>;
      final features = traffic['features'];
      if (features is List && features.isNotEmpty) {
        (sources['bake-shymkent-traffic'] as Map<String, dynamic>)['data'] = traffic;
      }
    } catch (_) {
    }
    try {
      final neighbourhoodText = await rootBundle.loadString(
        'data/import/osm-neighborhood-labels.geojson',
      );
      final neighbourhoods = jsonDecode(neighbourhoodText) as Map<String, dynamic>;
      final features = neighbourhoods['features'];
      if (features is List && features.isNotEmpty) {
        (sources['bake-neighborhood-labels'] as Map<String, dynamic>)['data'] = neighbourhoods;
      }
    } catch (_) {
    }

    final localStreetSource = sources['bake-local-street-label'] as Map<String, dynamic>?;
    if (localStreetSource != null) {
      localStreetSource['data'] = {
        'type': 'FeatureCollection',
        'features': [{
          'type': 'Feature',
          'properties': {'name': 'ул. Костанай'},
          'geometry': {
            'type': 'LineString',
            'coordinates': _kostanayStreetCoordinates,
          },
        }],
      };
    }
    final styleLayers = style['layers'] as List<dynamic>;
    Map<String, dynamic>? streetLayer;
    for (final layer in styleLayers.whereType<Map<String, dynamic>>()) {
      if (layer['id'] == 'bake-local-street-label') {
        streetLayer = layer;
        break;
      }
    }
    if (streetLayer != null) {
      final layout = streetLayer['layout'] as Map<String, dynamic>;
      layout['symbol-placement'] = 'line';
      layout['text-rotation-alignment'] = 'map';
      layout['text-field'] = ['get', 'name'];
      layout['text-font'] = ['Open Sans Regular'];
      layout['text-size'] = ['interpolate', ['linear'], ['zoom'], 11, 9, 15, 12, 17, 13];
      layout['text-max-angle'] = 30;
      layout['text-padding'] = 2;
      layout.remove('text-anchor');
      layout.remove('text-allow-overlap');
      layout.remove('text-ignore-placement');
      final paint = streetLayer['paint'] as Map<String, dynamic>;
      paint['text-color'] = '#514B68';
      paint['text-halo-color'] = '#F8FAFC';
      paint['text-halo-width'] = 1.5;
    }

    sources['bake-school-88'] = {
      'type': 'geojson',
      'data': {
        'type': 'FeatureCollection',
        'features': [{
          'type': 'Feature',
          'properties': {'name': 'Школа № 88'},
          'geometry': {
            'type': 'Point',
            'coordinates': [_school88Longitude, _school88Latitude],
          },
        }],
      },
    };
    styleLayers.add({
      'id': 'bake-school-88-label',
      'type': 'symbol',
      'source': 'bake-school-88',
      'minzoom': 13,
      'layout': {
        'symbol-placement': 'point',
        'text-field': ['get', 'name'],
        'text-font': ['Open Sans Regular'],
        'text-size': ['interpolate', ['linear'], ['zoom'], 13, 10, 17, 14],
        'text-anchor': 'top',
        'text-offset': [0, 0.55],
        'text-max-width': 12,
        'text-optional': true,
      },
      'paint': {
        'text-color': '#76551F',
        'text-halo-color': '#FFF9E9',
        'text-halo-width': 1.8,
      },
    });

    if (!mounted) return;
    setState(() {
      _styleString = jsonEncode(style);
      _dayStyleString = _styleString;
      _hasLocalMap = true;
      _mapLoaded = false;
    });
  }

  Future<void> _importMap() async {
    if (_isImporting) return;

    final selectedFiles = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['pmtiles'],
    );
    if (selectedFiles.isEmpty) return;

    final selectedPath = selectedFiles.first.path;
    if (selectedPath == null) {
      _showMessage('Не удалось открыть выбранный файл.');
      return;
    }

    setState(() => _isImporting = true);
    try {
      final source = File(selectedPath);
      if (!await source.exists()) {
        throw const FileSystemException('Файл не найден.');
      }

      final handle = await source.open();
      final magic = await handle.read(7);
      await handle.close();
      if (ascii.decode(magic, allowInvalid: true) != 'PMTiles') {
        throw const FormatException(
          'Это не PMTiles. Сначала распакуйте ZIP-архив.',
        );
      }

      final directory = await getApplicationDocumentsDirectory();
      final mapDirectory = Directory('${directory.path}/BAKE_MAPS');
      await mapDirectory.create(recursive: true);
      final destination = File('${mapDirectory.path}/$_mapFileName');
      final temporaryFile = File('${destination.path}.part');
      if (await temporaryFile.exists()) {
        await temporaryFile.delete();
      }
      await source.openRead().pipe(temporaryFile.openWrite());
      if (await destination.exists()) {
        await destination.delete();
      }
      final importedFile = await temporaryFile.rename(destination.path);
      await _applyLocalMap(importedFile);
      _showMessage('Карта Казахстана подключена.');
    } catch (error) {
      _showMessage('Не удалось подключить карту: $error');
    } finally {
      if (mounted) setState(() => _isImporting = false);
    }
  }

  void _toggleTheme() { if (!_hasLocalMap || _dayStyleString == null) { _showMessage('Сначала подключите карту BAKE MAPS.'); return; } if (_isNight) { setState(() { _isNight=false; _styleString=_dayStyleString!; _mapLoaded=false; }); return; } final style=jsonDecode(_styleString) as Map<String,dynamic>; for (final item in style['layers'] as List<dynamic>) { final layer=item as Map<String,dynamic>; final p=layer['paint']; if (p is! Map<String,dynamic>) continue; final id=layer['id']; if (id=='background') p['background-color']='#171B20'; if (id=='landcover'||id=='landuse') p['fill-color']='#293036'; if (id=='water') p['fill-color']='#172E3A'; if (id=='building') p['fill-color']='#343A40'; if (id=='roads-casing') p['line-color']='#343A40'; if (id=='roads') p['line-color']=['match',['get','class'],'motorway','#D69A45','trunk','#D19A50','primary','#C98D43','secondary','#B98142','tertiary','#A87943','minor','#8D765A','service','#77736B','#77736B']; if (id=='water-labels'||id=='road-labels'||id=='place-labels'||id=='house-numbers') { p['text-color']='#F4F1E8'; p['text-halo-color']='#252B30'; } } setState(() { _isNight=true; _styleString=jsonEncode(style); _mapLoaded=false; }); }

  void _clearAddressSearch() {
    _searchController.clear();
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _addressResults = [];
      _isSearchingAddress = false;
    });
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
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
  void dispose() {
    _positionSubscription?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _loadLocalMapIfPresent();
    WidgetsBinding.instance.addPostFrameCallback((_) => _initializeLocation());
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(
        children: [
          MapLibreMap(
            key: ValueKey(_styleString),
            styleString: _styleString,
            initialCameraPosition: const CameraPosition(
              target: LatLng(48.0196, 66.9237),
              zoom: 4.1,
            ),
            minMaxZoomPreference: const MinMaxZoomPreference(2, 19),
            compassEnabled: true,
            attributionEnabled: false,
            rotateGesturesEnabled: true,
            tiltGesturesEnabled: true,
            zoomGesturesEnabled: true,
            scrollGesturesEnabled: true,
            onMapCreated: _onMapCreated,
            onStyleLoadedCallback: _onStyleLoaded,
            onCameraMove: (position) => _currentZoom = position.zoom,
            onMapClick: (point, coordinates) => _handleMapTap(coordinates),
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
                  _MapControl(icon: Icons.add, onPressed: _zoomIn),
                  const SizedBox(width: 8),
                  _MapControl(icon: Icons.remove, onPressed: _zoomOut),
                  const SizedBox(width: 8),
                  _MapControl(icon: Icons.public, onPressed: _resetView),
                  const SizedBox(width: 8),
                  _MapControl(icon: _isNight ? Icons.light_mode : Icons.dark_mode, onPressed: _toggleTheme),
                ],
              ),
            ),
          ),
          Positioned(
            left: 16,
            right: 16,
            top: 78,
            child: SafeArea(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Material(
                    color: const Color(0xF211151B),
                    borderRadius: BorderRadius.circular(14),
                    child: TextField(
                      controller: _searchController,
                      textInputAction: TextInputAction.search,
                      onSubmitted: (_) => _searchAddress(),
                      onChanged: (_) => setState(() {}),
                      style: const TextStyle(color: Colors.white),
                      decoration: InputDecoration(
                        hintText: 'Адрес, микрорайон, дом',
                        hintStyle: const TextStyle(color: Colors.white60),
                        prefixIcon: const Icon(Icons.search, color: Color(0xFFF2C94C)),
                        suffixIcon: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_searchController.text.isNotEmpty || _addressResults.isNotEmpty)
                              IconButton(
                                tooltip: 'Очистить поиск',
                                onPressed: _clearAddressSearch,
                                icon: const Icon(Icons.close, color: Colors.white70),
                              ),
                            IconButton(
                              tooltip: 'Найти адрес',
                              onPressed: _isSearchingAddress ? null : _searchAddress,
                              icon: _isSearchingAddress
                                  ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                                  : const Icon(Icons.arrow_forward, color: Color(0xFFF2C94C)),
                            ),
                          ],
                        ),
                        filled: true,
                        fillColor: Colors.transparent,
                        contentPadding: const EdgeInsets.symmetric(vertical: 14),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: const BorderSide(color: Color(0x55F2C94C)),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: const BorderSide(color: Color(0x55F2C94C)),
                        ),
                      ),
                    ),
                  ),
                  if (_addressResults.isNotEmpty)
                    Container(
                      margin: const EdgeInsets.only(top: 6),
                      constraints: const BoxConstraints(maxHeight: 280),
                      decoration: BoxDecoration(
                        color: const Color(0xF211151B),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: const Color(0x55F2C94C)),
                      ),
                      child: ListView.separated(
                        shrinkWrap: true,
                        padding: EdgeInsets.zero,
                        itemCount: _addressResults.length,
                        separatorBuilder: (_, _) => const Divider(height: 1, color: Colors.white12),
                        itemBuilder: (context, index) {
                          final feature = _addressResults[index];
                          return ListTile(
                            dense: true,
                            leading: const Icon(Icons.location_on_outlined, color: Color(0xFFF2C94C)),
                            title: Text(_addressLabel(feature), style: const TextStyle(color: Colors.white, fontSize: 14)),
                            trailing: _currentPosition == null ? null : Text(
                              _formatDistance(_distanceToFeature(feature)),
                              style: const TextStyle(color: Color(0xFFF2C94C), fontSize: 12, fontWeight: FontWeight.w700),
                            ),
                            onTap: () => _selectAddress(feature),
                          );
                        },
                      ),
                    ),
                ],
              ),
            ),
          ),
          Positioned(
            left: 12,
            bottom: 76,
            child: SafeArea(
              child: Opacity(
                opacity: 0.70,
                child: SvgPicture.asset(
                  'assets/branding/bake-maps-logo.svg',
                  width: 112,
                  height: 36,
                  fit: BoxFit.contain,
                ),
              ),
            ),
          ),
          Positioned(
            right: 12,
            bottom: 18,
            child: SafeArea(
              child: Opacity(
                opacity: 0.62,
                child: Material(
                  color: Colors.transparent,
                  shape: const CircleBorder(),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: () => showDialog<void>(
                      context: context,
                      builder: (context) => AlertDialog(
                        title: const Text('Источники карты'),
                        content: const Text(
                          '© OpenStreetMap contributors\\n© OpenMapTiles\\nДанные OSM распространяются на условиях ODbL.',
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.of(context).pop(),
                            child: const Text('Закрыть'),
                          ),
                        ],
                      ),
                    ),
                    child: const SizedBox(
                      width: 32,
                      height: 32,
                      child: Icon(
                        Icons.info_outline,
                        size: 21,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),

          if (_selectedPoint != null)
            Positioned(
              left: 16, right: 16, bottom: 16,
              child: SafeArea(
                child: Container(
                  padding: const EdgeInsets.fromLTRB(16, 12, 10, 14),
                  decoration: BoxDecoration(
                    color: const Color(0xF211151B),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: const Color(0x99F2C94C)),
                    boxShadow: const [BoxShadow(color: Colors.black45, blurRadius: 18, offset: Offset(0, 5))],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        const Icon(Icons.location_on, color: Color(0xFFF2C94C)),
                        const SizedBox(width: 8),
                        Expanded(child: Text(_selectedAddress, maxLines: 2, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 15))),
                        IconButton(tooltip: 'Закрыть', onPressed: _closeSelectedPoint,
                          icon: const Icon(Icons.close, color: Colors.white70)),
                      ]),
                      Text(_isResolvingPoint ? 'Определяем адрес…' : _routeSummary(),
                        style: const TextStyle(color: Color(0xFFF2C94C), fontSize: 13)),
                      const SizedBox(height: 10),
                      SizedBox(width: double.infinity, child: FilledButton.icon(
                        onPressed: _isBuildingRoute ? null : _buildRoute,
                        style: FilledButton.styleFrom(backgroundColor: const Color(0xFFF2C94C), foregroundColor: const Color(0xFF11151B)),
                        icon: _isBuildingRoute
                          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.directions),
                        label: Text(_isBuildingRoute ? 'Строим маршрут…' : 'Маршрут'),
                      )),
                    ],
                  ),
                ),
              ),
            ),
          if (_selectedPoint == null)
            Positioned(
            right: 18,
            bottom: 88,
            child: SafeArea(
              child: FloatingActionButton(
                heroTag: 'my-location',
                tooltip: 'Моё местоположение',
                onPressed: _isGettingLocation ? null : _goToMyLocation,
                backgroundColor: const Color(0xEE11151B),
                foregroundColor: const Color(0xFFF2C94C),
                child: _isGettingLocation
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.my_location),
              ),
            ),
          ),
          if (_selectedPoint == null)
            Positioned(
            right: 16,
            bottom: 16,
            child: SafeArea(
              child: FloatingActionButton.extended(
                heroTag: 'import-kazakhstan-map',
                onPressed: _isImporting ? null : _importMap,
                backgroundColor: const Color(0xFFF2C94C),
                foregroundColor: const Color(0xFF11151B),
                icon: _isImporting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Color(0xFF11151B),
                        ),
                      )
                    : Icon(_hasLocalMap ? Icons.check_circle : Icons.folder_open),
                label: Text(_isImporting
                    ? 'Подключение…'
                    : _hasLocalMap
                        ? 'Карта подключена'
                        : 'Подключить карту'),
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
