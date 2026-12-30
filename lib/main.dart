import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:geolocator/geolocator.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:path_provider/path_provider.dart';
import 'services/bake_offline_geocoder.dart';


List<Map<String, dynamic>> _featuresForMap(List<Map<String, dynamic>> saved) {
  final result = <Map<String, dynamic>>[];
  for (final feature in saved) {
    result.add(feature);
    final properties = feature['properties'];
    final geometry = feature['geometry'];
    if (properties is! Map || geometry is! Map) continue;
    final kind = properties['kind'];
    final coordinates = geometry['coordinates'];
    if (kind == 'crossing' && geometry['type'] == 'LineString' &&
        coordinates is List && coordinates.length >= 2) {
      final first = coordinates.first;
      final last = coordinates.last;
      if (first is! List || last is! List || first.length < 2 || last.length < 2 ||
          first[0] is! num || first[1] is! num || last[0] is! num || last[1] is! num) continue;
      final lon1 = (first[0] as num).toDouble();
      final lat1 = (first[1] as num).toDouble();
      final lon2 = (last[0] as num).toDouble();
      final lat2 = (last[1] as num).toDouble();
      final latRad = (lat1 + lat2) * 0.5 * math.pi / 180;
      final dx = (lon2 - lon1) * 111320 * math.cos(latRad);
      final dy = (lat2 - lat1) * 110540;
      final length = math.sqrt(dx * dx + dy * dy);
      if (length < 0.5) continue;
      final tx = dx / length;
      final ty = dy / length;
      final nx = -ty;
      final ny = tx;
      final count = (length / 0.8).floor().clamp(4, 20).toInt();
      final spacing = length / (count + 1);
      List<double> point(double east, double north) => [
        lon1 + east / (111320 * math.cos(latRad)),
        lat1 + north / 110540,
      ];
      for (var i = 0; i < count; i++) {
        final along = spacing * (i + 1);
        final cx = tx * along;
        final cy = ty * along;
        const halfStripe = 0.22;
        const halfDepth = 1.5;
        final ring = <List<double>>[
          point(cx - tx * halfStripe - nx * halfDepth, cy - ty * halfStripe - ny * halfDepth),
          point(cx + tx * halfStripe - nx * halfDepth, cy + ty * halfStripe - ny * halfDepth),
          point(cx + tx * halfStripe + nx * halfDepth, cy + ty * halfStripe + ny * halfDepth),
          point(cx - tx * halfStripe + nx * halfDepth, cy - ty * halfStripe + ny * halfDepth),
        ];
        ring.add(ring.first);
        result.add({
          'type': 'Feature',
          'id': (feature['id'] ?? 'crossing').toString() + '-zebra-' + i.toString(),
          'properties': {'kind': 'crossing_zebra', 'name': '', 'kind_label': ''},
          'geometry': {'type': 'Polygon', 'coordinates': [ring]},
        });
      }
    }
    if (kind == 'camera' && geometry['type'] == 'Point' &&
        coordinates is List && coordinates.length >= 2 &&
        coordinates[0] is num && coordinates[1] is num) {
      final lon = (coordinates[0] as num).toDouble();
      final lat = (coordinates[1] as num).toDouble();
      final range = (properties['range_m'] as num?)?.toDouble() ?? 50.0;
      final bearing = (properties['bearing_deg'] as num?)?.toDouble() ?? 0.0;
      final viewAngle = (properties['view_angle_deg'] as num?)?.toDouble() ?? 90.0;
      if (range <= 0) continue;
      final latRad = lat * math.pi / 180;
      final ring = <List<double>>[[lon, lat]];
      for (var step = 0; step <= 24; step++) {
        final angle = (bearing - viewAngle / 2 + viewAngle * step / 24) * math.pi / 180;
        final east = math.sin(angle) * range;
        final north = math.cos(angle) * range;
        ring.add([
          lon + east / (111320 * math.cos(latRad)),
          lat + north / 110540,
        ]);
      }
      ring.add([lon, lat]);
      result.add({
        'type': 'Feature',
        'id': (feature['id'] ?? 'camera').toString() + '-coverage',
        'properties': {'kind': 'camera_coverage', 'name': '', 'kind_label': ''},
        'geometry': {'type': 'Polygon', 'coordinates': [ring]},
      });
    }
  }
  return result;
}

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

class _KazakhstanMapScreenState extends State<KazakhstanMapScreen> with WidgetsBindingObserver {
  static const String _mapFileName = 'kazakhstan.pmtiles';
  static const MethodChannel _sharedChannel = MethodChannel('com.bakemaps.admin/pmtiles');
  static const MethodChannel _routerChannel = MethodChannel('com.bakemaps.bake_maps/router');
  static const MethodChannel _motionChannel = MethodChannel('com.bakemaps.bake_maps/motion/control');
  static const EventChannel _motionEvents = EventChannel('com.bakemaps.bake_maps/motion/events');
  List<Map<String, dynamic>> _sharedFeatures = [];
  List<Map<String, dynamic>> _bundledGeocoderFeatures = [];
  bool _geocoderGeoJsonLoaded = false;
  bool _hasSharedEditsFolder = false;
  bool _isImportingAddressDb = false;
  bool _isOfflineGeocoderReady = false;

  static const double _school88Longitude = 69.580555;
  static const double _school88Latitude = 42.389204;

  // Do not use manually guessed neighborhood coordinates. Address search
  // must resolve neighborhood names through the geocoders and OSM data.
  String _normalizeLocalQuery(String value) => BakeOfflineGeocoder.normalize(value);

  Future<bool> _hasInternetAccess() async {
    try {
      final addresses = await InternetAddress.lookup('photon.komoot.io')
          .timeout(const Duration(seconds: 2));
      return addresses.isNotEmpty && addresses.first.rawAddress.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  String _normalizeMicrodistrictQuery(String value) {
    final normalized = _normalizeLocalQuery(value);
    // Rewrite only explicit microdistrict queries, never ordinary numbers.
    final match = RegExp(
      r'^(?:мкр\s*)?(\d{1,2})\s*(?:-й|-ый|-ой|-ші)?\s*(?:мкр|микрорайон|шағын ауданы?)$',
    ).firstMatch(normalized);
    if (match == null) return value.trim();
    return '${match.group(1)}-й микрорайон';
  }

  List<double>? _searchPointForGeometry(dynamic geometry) {
    if (geometry is! Map) return null;
    final coordinates = geometry['coordinates'];
    final points = <List<double>>[];
    void collect(dynamic value) {
      if (value is List && value.length >= 2 && value[0] is num && value[1] is num) {
        points.add([(value[0] as num).toDouble(), (value[1] as num).toDouble()]);
      } else if (value is List) {
        for (final child in value) {
          collect(child);
        }
      }
    }
    collect(coordinates);
    if (points.isEmpty) return null;
    final longitude = points.fold<double>(0, (sum, point) => sum + point[0]) / points.length;
    final latitude = points.fold<double>(0, (sum, point) => sum + point[1]) / points.length;
    return [longitude, latitude];
  }

  List<Map<String, dynamic>> _localAddressResults(String query) {
    final terms = _normalizeLocalQuery(query).split(' ').where((v) => v.isNotEmpty).toList();
    if (terms.isEmpty) return [];
    final results = <Map<String, dynamic>>[];
    final candidates = <Map<String, dynamic>>[..._sharedFeatures, ..._bundledGeocoderFeatures];
    for (final feature in candidates) {
      final properties = feature['properties'];
      if (properties is! Map) continue;
      final point = _searchPointForGeometry(feature['geometry']);
      if (point == null) continue;
      final aliases = properties['aliases'] is List ? properties['aliases'] as List : const [];
      final searchable = _normalizeLocalQuery([
        properties['name'], properties['name:ru'], properties['name:kk'],
        properties['number'], properties['street'], properties['district'],
        properties['city'], properties['kind_label'], properties['note'],
        properties['class'], ...aliases,
      ].where((v) => v != null).join(' '));
      if (!terms.every(searchable.contains)) continue;
      final localProperties = Map<String, dynamic>.from(properties);
      results.add({
        'type': 'Feature',
        'properties': {
          ...localProperties,
          'name': localProperties['name'] ?? localProperties['name:ru'] ?? localProperties['street'] ?? localProperties['kind_label'] ?? 'Объект BAKE',
          'street': localProperties['street'] ?? (localProperties['kind'] == 'house_number' ? localProperties['name'] : null),
          'housenumber': localProperties['number'] ?? localProperties['housenumber'] ?? localProperties['house_number'],
          'local': true,
          'source': localProperties['source'] ?? 'BAKE ADMIN',
          'local_priority': localProperties['source'] == 'BAKE ADMIN' ? 2 : 1,
        },
        'geometry': {'type': 'Point', 'coordinates': point},
      });
    }
    results.sort((a, b) {
      final ap = a['properties'] as Map<String, dynamic>;
      final bp = b['properties'] as Map<String, dynamic>;
      final priority = ((bp['local_priority'] as num?)?.toInt() ?? 0)
          .compareTo((ap['local_priority'] as num?)?.toInt() ?? 0);
      if (priority != 0) return priority;
      return _distanceToFeature(a).compareTo(_distanceToFeature(b));
    });
    return results;
  }

  MapLibreMapController? _mapController;
  String _styleString = '{"version":8,"name":"BAKE MAPS offline placeholder","sources":{},"layers":[{"id":"offline-background","type":"background","paint":{"background-color":"#F8FAFC"}}]}';
  bool _mapLoaded = false;
  bool _isImporting = false;
  bool _isImportingGraph = false;
  bool _isGraphReady = false;
  bool _hasLocalMap = false;
  bool _isNight = false;
  String? _dayStyleString;
  final TextEditingController _searchController = TextEditingController();
  Timer? _addressSearchDebounce;
  List<Map<String, dynamic>> _addressResults = [];
  bool _isSearchingAddress = false;
  Position? _currentPosition;
  int _displaySpeedKmh = 0;
  int? _displaySpeedLimitKmh;
  bool _speedLookupInProgress = false;
  bool _schoolZoneActive = false;
  bool _speedBumpActive = false;
  int _lastSpeedLookupAtMs = 0;
  StreamSubscription<Position>? _positionSubscription;
  StreamSubscription<dynamic>? _motionSubscription;
  LatLng? _birdInertialPoint;
  int _birdInertialAtMs = 0;
  Position? _pendingGpsPosition;
  bool _gpsUpdateInProgress = false;
  bool _hasCenteredOnLocation = false;
  double _currentZoom = 15.0;
  Timer? _cameraFollowHoldTimer;
  int _activeMapPointers = 0;
  bool _cameraFollowPaused = false;
  bool _cameraFollowInProgress = false;
  bool _isGettingLocation = false;
  LatLng? _selectedPoint;
  String _selectedAddress = '';
  double? _routeDistanceKm;
  double? _routeDurationMinutes;
  bool _isResolvingPoint = false;
  bool _isBuildingRoute = false;
  bool _isNavigating = false;
  bool _isRerouting = false;
  int _routeRequestId = 0;
  List<LatLng> _routePoints = [];
  List<Map<String, dynamic>> _routeAlternatives = [];
  int _selectedRouteIndex = 0;
  LatLng? _destinationRoadPoint;
  bool _isPickingDestination = false;
  LatLng? _pendingDestinationPoint;
  bool _rebuildRouteAfterDestinationMove = false;
  List<Map<String, dynamic>> _navigationSteps = [];
  int _navigationStepIndex = 0;
  int _routeProgressIndex = 0;
  String _navigationInstruction = '';
  String _navigationRoadName = '';
  double _distanceToNextManeuver = 0;
  double _navigationBearing = 0;
  double _cameraBearing = 0;
  LatLng? _previousGpsPoint;
  LatLng? _lastMarkerPoint;
  bool _birdStyleReady = false;
  bool _birdFrameLoopActive = false;
  bool _birdFrameRenderInProgress = false;
  bool _birdViewportPaddingApplied = false;
  int? _birdFrameCallbackId;
  Future<void>? _birdLayerSetupFuture;
  int _birdGpsAnchorElapsedMs = 0;
  int _birdGpsFixIntervalMs = 1000;
  int _birdLastCameraUpdateMs = 0;
  int _birdLastSourceUpdateMs = 0;
  bool _birdCameraUpdateInProgress = false;
  double _birdSpeedMetersPerSecond = 0;
  double _birdHeading = 0;
  double _birdCorrectionLatitude = 0;
  double _birdCorrectionLongitude = 0;
  int _birdCorrectionStartedAtMs = 0;
  DateTime? _lastRerouteAt;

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

  double _remainingRouteMeters() {
    if (_routePoints.length < 2) return 0;
    final start = _routeProgressIndex.clamp(0, _routePoints.length - 1).toInt();
    var total = 0.0;
    for (var i = start; i < _routePoints.length - 1; i++) {
      final a = _routePoints[i];
      final b = _routePoints[i + 1];
      total += Geolocator.distanceBetween(
        a.latitude, a.longitude, b.latitude, b.longitude,
      );
    }
    return total;
  }

  Future<void> _initializeRouter() async {
    try {
      final status = await _routerChannel.invokeMapMethod<String, dynamic>('initRouter');
      if (mounted) setState(() => _isGraphReady = status?['ready'] == true);
    } catch (_) {
      if (mounted) setState(() => _isGraphReady = false);
    }
  }

  Future<void> _importGraph() async {
    if (_isImportingGraph) return;
    setState(() => _isImportingGraph = true);
    try {
      final result = await _routerChannel.invokeMapMethod<String, dynamic>('pickAndImportGraph');
      if (!mounted) return;
      final ready = result?['ready'] == true;
      setState(() => _isGraphReady = ready);
      if (ready) _showMessage('Граф дорог загружен. Можно строить маршрут.');
    } on PlatformException catch (error) {
      if (mounted) _showMessage('Не удалось загрузить граф: ${error.message ?? error.code}');
    } finally {
      if (mounted) setState(() => _isImportingGraph = false);
    }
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
      final streamSettings = Platform.isAndroid
          ? AndroidSettings(
              accuracy: LocationAccuracy.bestForNavigation,
              distanceFilter: 0,
              intervalDuration: const Duration(milliseconds: 500),
              forceLocationManager: true,
            )
          : const LocationSettings(
              accuracy: LocationAccuracy.bestForNavigation,
              distanceFilter: 0,
            );
      _positionSubscription = Geolocator.getPositionStream(
        locationSettings: streamSettings,
      ).listen(_enqueueUserPosition);
    } catch (error) {
      if (mounted) _showMessage('Не удалось определить GPS: $error');
    } finally {
      _isGettingLocation = false;
    }
  }

  void _enqueueUserPosition(Position position) {
    _pendingGpsPosition = position;
    if (_gpsUpdateInProgress) return;
    _gpsUpdateInProgress = true;
    unawaited(_drainGpsUpdates());
  }

  Future<void> _drainGpsUpdates() async {
    try {
      while (mounted && _pendingGpsPosition != null) {
        final position = _pendingGpsPosition!;
        _pendingGpsPosition = null;
        try {
          await _updateUserPosition(position);
        } catch (error) {
          debugPrint('BAKE MAPS GPS update failed: $error');
        }
      }
    } finally {
      _gpsUpdateInProgress = false;
      if (mounted && _pendingGpsPosition != null) {
        final pending = _pendingGpsPosition!;
        _pendingGpsPosition = null;
        _enqueueUserPosition(pending);
      }
    }
  }

  Future<void> _refreshSpeedIndicators(Position position) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_speedLookupInProgress || now - _lastSpeedLookupAtMs < 700) return;
    _speedLookupInProgress = true;
    _lastSpeedLookupAtMs = now;
    try {
      final actualSpeed = position.speed.isFinite
          ? (position.speed * 3.6).round().clamp(0, 250).toInt()
          : 0;
      final snap = await _routerChannel.invokeMapMethod<String, dynamic>(
        'snapToRoad',
        {
          'latitude': position.latitude,
          'longitude': position.longitude,
          'maxDistanceMeters': 60.0,
          'bearing': position.speed >= 0.8 && position.heading.isFinite
              ? position.heading
              : null,
          'speedKmh': (position.speed * 3.6).clamp(0.0, 250.0),
        },
      );
      int? roadLimit = (snap?['speedKmh'] as num?)?.round();
      if (roadLimit == 50) roadLimit = 60;

      var nearestSchool = double.infinity;
      var nearestBump = double.infinity;
      var nearestSpeedSign = double.infinity;
      int? signedLimit;
      for (final feature in _sharedFeatures) {
        final properties = feature['properties'];
        final geometry = feature['geometry'];
        if (properties is! Map || geometry is! Map ||
            geometry['type'] != 'Point') {
          continue;
        }
        final kind = (properties['kind'] ?? '').toString().toLowerCase();
        final distance = _distanceToFeature(feature);
        if (!distance.isFinite) continue;
        if (kind == 'school' && distance < nearestSchool) {
          nearestSchool = distance;
        } else if (kind == 'speed_bump' && distance < nearestBump) {
          nearestBump = distance;
        } else if (kind == 'road_sign') {
          final code = (properties['sign_code'] ?? '').toString().toLowerCase();
          final match = RegExp(r'^speed_(20|40|60|80|110|120)$').firstMatch(code);
          if (match != null && distance < nearestSpeedSign) {
            nearestSpeedSign = distance;
            signedLimit = int.tryParse(match.group(1)!);
          }
        }
      }

      final bumpActive = nearestBump <= (_speedBumpActive ? 28.0 : 20.0);
      final schoolActive = nearestSchool <= (_schoolZoneActive ? 95.0 : 80.0);
      if (bumpActive) {
        roadLimit = 20;
      } else if (schoolActive) {
        roadLimit = 40;
      } else if (signedLimit != null && nearestSpeedSign <= 35.0) {
        roadLimit = signedLimit;
      }

      if (!mounted) return;
      setState(() {
        _displaySpeedKmh = actualSpeed;
        _speedBumpActive = bumpActive;
        _schoolZoneActive = schoolActive;
        if (roadLimit != null) _displaySpeedLimitKmh = roadLimit;
      });
    } catch (error) {
      debugPrint('BAKE MAPS speed indicator update failed: $error');
    } finally {
      _speedLookupInProgress = false;
    }
  }

  Future<void> _updateUserPosition(Position position) async {
    if (!mounted) return;
    if (_isNavigating) {
      if (!position.accuracy.isFinite || position.accuracy > 35) return;
      // Match the native driver's GPS validity window and reject stale or
      // out-of-order fixes before route progress is changed.
      final timestampAge = DateTime.now().difference(position.timestamp).inMilliseconds;
      if (timestampAge > 30000 || timestampAge < -1000) return;
      final fixElapsed = _birdNowMs() - timestampAge;
      if (_birdLastFixElapsedMs > 0 && fixElapsed <= _birdLastFixElapsedMs) return;
    }
    setState(() => _currentPosition = position);
    unawaited(_refreshSpeedIndicators(position));
    if (!_hasCenteredOnLocation && _mapLoaded) {
      _hasCenteredOnLocation = true;
      await _mapController?.animateCamera(CameraUpdate.newCameraPosition(
        CameraPosition(target: LatLng(position.latitude, position.longitude), zoom: 15),
      ));
    }
    if (_isNavigating) {
      final routeLockedPoint = await _updateNavigationProgress(position);
      // Never feed raw parking/side-street GPS coordinates into the bird animation.
      if (routeLockedPoint != null && _lastRouteMatchDistanceMeters <= 40.0) {
        _acceptBirdGpsFix(position, routeLockedPoint);
      }
      return;
    }
    await _drawUserLocation();
    await _followUserCamera(position);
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
        circles.add(CircleOptions(
          geometry: LatLng(position.latitude, position.longitude),
          circleRadius: accuracyPixels, circleColor: '#4285F4',
          circleOpacity: 0.12, circleStrokeColor: '#4285F4',
          circleStrokeOpacity: 0.28, circleStrokeWidth: 1,
        ));
      }
      if (_selectedPoint != null && !_isPickingDestination) {
        circles.add(CircleOptions(
          geometry: _selectedPoint!, circleRadius: 11, circleColor: '#F2C94C',
          circleOpacity: 1, circleStrokeColor: '#11151B', circleStrokeWidth: 3,
        ));
      }
      if (circles.isNotEmpty) await controller.addCircles(circles);
      if (position != null) await _updateNavigationMarker(position);
    } catch (_) {}
  }

  double _bearingBetween(LatLng from, LatLng to) {
    final lat1 = from.latitude * math.pi / 180;
    final lat2 = to.latitude * math.pi / 180;
    final dLon = (to.longitude - from.longitude) * math.pi / 180;
    final y = math.sin(dLon) * math.cos(lat2);
    final x = math.cos(lat1) * math.sin(lat2) -
        math.sin(lat1) * math.cos(lat2) * math.cos(dLon);
    return (math.atan2(y, x) * 180 / math.pi + 360) % 360;
  }

  double _lastRouteMatchDistanceMeters = double.infinity;

  int _routeSearchEndIndex(int start) {
    if (_routePoints.length < 2) return start;
    final speed = _currentPosition?.speed ?? 0.0;
    final lookAheadMeters = (speed.isFinite ? speed * 3.0 + 80.0 : 150.0)
        .clamp(150.0, 250.0).toDouble();
    var coveredMeters = 0.0;
    var end = start;
    while (end < _routePoints.length - 2 && coveredMeters < lookAheadMeters) {
      final a = _routePoints[end];
      final b = _routePoints[end + 1];
      coveredMeters += Geolocator.distanceBetween(
        a.latitude, a.longitude, b.latitude, b.longitude,
      );
      end++;
    }
    return end;
  }

  LatLng _snapPositionToActiveRoute(Position position) {
    final raw = LatLng(position.latitude, position.longitude);
    if (!_isNavigating || _routePoints.length < 2) {
      _lastRouteMatchDistanceMeters = double.infinity;
      return raw;
    }
    final lastSegment = _routeProgressIndex.clamp(0, _routePoints.length - 2).toInt();
    // Search a distance-based forward window: dense route geometry must not
    // trap matching inside a fixed number of tiny segments.
    // Navigation progress remains monotonic; passed segments are never revisited.
    final start = lastSegment;
    final end = _routeSearchEndIndex(lastSegment);
    final latScale = 111320.0;
    final lonScale = 111320.0 * math.cos(position.latitude * math.pi / 180).abs().clamp(0.01, 1.0);
    var bestScore = double.infinity, bestDistance = double.infinity;
    var forwardMeters = 0.0;
    LatLng? bestPoint;
    var bestSegment = lastSegment, bestBearing = _navigationBearing;
    for (var i = start; i <= end; i++) {
      final a = _routePoints[i], b = _routePoints[i + 1];
      final segmentBearing = _bearingBetween(a, b);
      // Course can be unreliable while parked or in a parking area.
      // Do not reject the road projection solely because GPS heading disagrees.
      final ax = (a.longitude - position.longitude) * lonScale;
      final ay = (a.latitude - position.latitude) * latScale;
      final bx = (b.longitude - position.longitude) * lonScale;
      final by = (b.latitude - position.latitude) * latScale;
      final dx = bx - ax, dy = by - ay, lengthSquared = dx * dx + dy * dy;
      final t = lengthSquared < 0.01 ? 0.0 : (-(ax * dx + ay * dy) / lengthSquared).clamp(0.0, 1.0);
      final px = ax + t * dx, py = ay + t * dy;
      final distance = math.sqrt(px * px + py * py);
      final score = distance + forwardMeters * 0.08;
      if (score < bestScore) {
        bestScore = score; bestDistance = distance; bestSegment = i; bestBearing = segmentBearing;
        bestPoint = LatLng(position.latitude + py / latScale, position.longitude + px / lonScale);
      }
      forwardMeters += Geolocator.distanceBetween(
        a.latitude, a.longitude, b.latitude, b.longitude,
      );
    }
    _lastRouteMatchDistanceMeters = bestDistance;
    if (bestPoint == null || bestDistance > 40.0) return raw;
    _routeProgressIndex = bestSegment;
    _birdRouteSegmentIndex = bestSegment;
    _navigationBearing = bestBearing;
    return bestPoint;
  }

  final Stopwatch _birdClock = Stopwatch()..start();
  LatLng? _birdGpsAnchor;
  double _birdBearingTo = 0;
  int _birdLastFixElapsedMs = 0;
  int _birdRouteSegmentIndex = 0;
  int _lastRemainingRouteDrawMs = 0;
  bool _remainingRouteDrawInProgress = false;

  int _birdNowMs() => _birdClock.elapsedMilliseconds;

  LatLng _birdDestinationPoint(LatLng origin, double bearingDegrees, double distanceMeters) {
    const earthRadius = 6371000.0;
    final angular = distanceMeters / earthRadius, bearing = bearingDegrees * math.pi / 180;
    final lat1 = origin.latitude * math.pi / 180, lon1 = origin.longitude * math.pi / 180;
    final lat2 = math.asin(math.sin(lat1) * math.cos(angular) +
        math.cos(lat1) * math.sin(angular) * math.cos(bearing));
    final lon2 = lon1 + math.atan2(math.sin(bearing) * math.sin(angular) * math.cos(lat1),
        math.cos(angular) - math.sin(lat1) * math.sin(lat2));
    return LatLng(lat2 * 180 / math.pi, ((lon2 * 180 / math.pi + 540) % 360) - 180);
  }


  // Bake Taxi's native MapLibre interpolation: short prediction between fixes
  // and a 350 ms correction blend when a new GPS fix arrives.
  LatLng? _birdPositionAt(int nowMs) {
    final inertialPoint = _birdInertialPoint;
    if (inertialPoint != null &&
        nowMs >= _birdInertialAtMs &&
        nowMs - _birdInertialAtMs <= 200) {
      return inertialPoint;
    }
    final anchor = _birdGpsAnchor ?? _lastMarkerPoint;
    if (anchor == null) return null;
    final horizon = (_birdGpsFixIntervalMs + 400).clamp(0, 1500).toInt();
    final age = (nowMs - _birdGpsAnchorElapsedMs).clamp(0, horizon).toInt();
    final predicted = _birdSpeedMetersPerSecond >= 0.833
        ? _birdDestinationPoint(anchor, _birdHeading, _birdSpeedMetersPerSecond * age / 1000.0)
        : anchor;
    final correctionAge = (nowMs - _birdCorrectionStartedAtMs).clamp(0, 350).toInt();
    final correction = 1.0 - correctionAge / 350.0;
    return LatLng(predicted.latitude + _birdCorrectionLatitude * correction,
        predicted.longitude + _birdCorrectionLongitude * correction);
  }

  Future<void> _startBirdMotionFusion() async {
    _motionSubscription ??= _motionEvents.receiveBroadcastStream().listen(
      (dynamic event) {
        if (!_isNavigating || event is! Map) return;
        final latitude = (event['latitude'] as num?)?.toDouble();
        final longitude = (event['longitude'] as num?)?.toDouble();
        final bearing = (event['bearing'] as num?)?.toDouble();
        if (latitude == null || longitude == null || bearing == null ||
            !latitude.isFinite || !longitude.isFinite || !bearing.isFinite ||
            latitude < -90 || latitude > 90 || longitude < -180 || longitude > 180) return;
        final delta = ((bearing - _birdBearingTo + 540.0) % 360.0) - 180.0;
        if (delta.abs() >= 0.5) {
          _birdBearingTo = (_birdBearingTo + delta * 0.35 + 360.0) % 360.0;
          _birdHeading = _birdBearingTo;
        }
        _birdInertialPoint = LatLng(latitude, longitude);
        _birdInertialAtMs = _birdNowMs();
      },
      onError: (Object _) {},
    );
    try {
      await _motionChannel.invokeMethod<bool>('startMotionFusion');
    } catch (_) {}
  }

  void _stopBirdMotionFusion() {
    final subscription = _motionSubscription;
    _motionSubscription = null;
    if (subscription != null) unawaited(subscription.cancel());
    unawaited(_motionChannel.invokeMethod<void>('stopMotionFusion').catchError((_) {}));
    _birdInertialPoint = null;
    _birdInertialAtMs = 0;
  }

  void _acceptBirdGpsFix(Position position, LatLng target) {
    final now = _birdNowMs();
    final previousPosition = _birdGpsAnchor ?? _lastMarkerPoint;
    final reportedSpeed = position.speed.isFinite ? position.speed : 0.0;

    // Same standstill filter as the native driver: ignore sub-2 m GPS jitter
    // while moving slower than 3 km/h; do not invent speed from GPS displacement.
    if (previousPosition != null && reportedSpeed < 0.833) {
      final drift = Geolocator.distanceBetween(
        previousPosition.latitude, previousPosition.longitude,
        target.latitude, target.longitude,
      );
      if (drift < 2.0) return;
    }

    final timestampAge = DateTime.now().difference(position.timestamp).inMilliseconds;
    if (timestampAge > 30000 || timestampAge < -1000) return;
    final fixElapsed = now - timestampAge;
    if (_birdLastFixElapsedMs > 0 && fixElapsed <= _birdLastFixElapsedMs) return;

    if (_birdLastFixElapsedMs > 0 && fixElapsed > _birdLastFixElapsedMs) {
      _birdGpsFixIntervalMs = (fixElapsed - _birdLastFixElapsedMs).clamp(250, 2500).toInt();
    }

    final current = _birdPositionAt(now) ?? _lastMarkerPoint ?? target;
    _birdInertialPoint = null;
    _birdInertialAtMs = 0;
    unawaited(_motionChannel.invokeMethod<void>('motionGpsFix', {
      'latitude': position.latitude,
      'longitude': position.longitude,
      'accuracy': position.accuracy,
      'speed': reportedSpeed,
      'bearing': position.heading.isFinite &&
              position.heading >= 0 && position.heading <= 360
          ? position.heading
          : null,
      'timestamp': position.timestamp.millisecondsSinceEpoch,
    }).catchError((_) {}));
    final moving = reportedSpeed >= 0.833;
    final canRotate = moving && reportedSpeed >= 1.389;
    final hasGpsBearing = position.heading.isFinite &&
        position.heading >= 0 && position.heading <= 360;
    final nextBearing = !canRotate
        ? _birdBearingTo
        : (_lastRouteMatchDistanceMeters <= 40.0
            ? _navigationBearing
            : (hasGpsBearing ? position.heading : _birdBearingTo));
    final normalized = ((nextBearing % 360.0) + 360.0) % 360.0;

    if (canRotate) {
      final delta = ((normalized - _birdBearingTo + 540.0) % 360.0) - 180.0;
      if (delta.abs() >= 5.0) {
        _birdBearingTo = (_birdBearingTo + delta * 0.38 + 360.0) % 360.0;
      }
    }

    final ageAtReceipt = (now - fixElapsed).clamp(0, 1500).toInt();
    final baseAtNow = moving
        ? _birdDestinationPoint(target, normalized, reportedSpeed * ageAtReceipt / 1000.0)
        : current;
    _birdCorrectionLatitude = current.latitude - baseAtNow.latitude;
    _birdCorrectionLongitude = current.longitude - baseAtNow.longitude;
    _birdCorrectionStartedAtMs = now;

    // The native engine keeps the visible marker continuous while resetting
    // its GPS anchor; it never publishes the raw GPS point as an instant jump.
    _birdGpsAnchor = moving ? target : current;
    _birdGpsAnchorElapsedMs = fixElapsed;
    _birdSpeedMetersPerSecond = moving ? reportedSpeed : 0.0;
    if (moving) _birdHeading = _birdBearingTo;
    _birdLastFixElapsedMs = fixElapsed;

    if (_isNavigating) _startBirdFrameLoop();
  }

  Future<void> _setBirdViewportPadding(bool enabled) async {
    final controller = _mapController;
    if (controller == null || !_mapLoaded || _birdViewportPaddingApplied == enabled) return;
    final height = MediaQuery.sizeOf(context).height;
    final wasInProgress = _cameraFollowInProgress;
    _cameraFollowInProgress = true;
    try {
      // A 20% top inset shifts MapLibre's camera center to 60% of viewport height.
      await controller.setPadding(top: enabled ? height * 0.20 : 0.0, animated: false);
      _birdViewportPaddingApplied = enabled;
    } finally {
      _cameraFollowInProgress = wasInProgress;
    }
  }

  Future<void> _followBirdCamera(LatLng point, double bearing, double speed) async {
    final controller = _mapController;
    if (controller == null || !_mapLoaded || _cameraFollowPaused || _birdCameraUpdateInProgress) return;
    _birdCameraUpdateInProgress = true;
    try {
      await _setBirdViewportPadding(true);
      final speedKmh = speed.isFinite ? (speed * 3.6).clamp(0.0, 250.0) : 0.0;
      // Keep the normal 17.8 -> 15.7 speed range; add a small zoom-in
      // only when the active instruction is an actual upcoming turn.
      final baseZoom = 17.8 - 2.1 * (speedKmh / 60.0).clamp(0.0, 1.0);
      final instruction = _navigationInstruction.toLowerCase();
      final approachingTurn = instruction.contains('налево') ||
          instruction.contains('направо') || instruction.contains('развер') ||
          instruction.contains('съезд');
      final turnDistance = _distanceToNextManeuver;
      final turnZoom = approachingTurn && turnDistance > 0 && turnDistance < 400
          ? 0.55 * ((400.0 - turnDistance) / 400.0).clamp(0.0, 1.0)
          : 0.0;
      final zoom = (baseZoom + turnZoom).clamp(0.0, 17.8).toDouble();
      final cameraTargetBearing = _lastRouteMatchDistanceMeters <= 40.0
          ? _navigationBearing
          : bearing;
      final bearingDelta = ((cameraTargetBearing - _cameraBearing + 540.0) % 360.0) - 180.0;
      _cameraBearing = (_cameraBearing + bearingDelta * 0.75 + 360.0) % 360.0;
      const tilt = 45.0;
      _cameraFollowInProgress = true;
      try {
      await controller.animateCamera(
          CameraUpdate.newCameraPosition(CameraPosition(target: point, zoom: zoom, bearing: _cameraBearing, tilt: tilt)),
          duration: const Duration(milliseconds: 220),
        );
      } finally {
        _cameraFollowInProgress = false;
      }
    } finally {
      _birdCameraUpdateInProgress = false;
    }
  }

  LatLng _snapBirdEstimateToRemainingRoute(LatLng point) {
    if (_routePoints.length < 2) return point;
    final start = _birdRouteSegmentIndex.clamp(0, _routePoints.length - 2).toInt();
    final end = _routeSearchEndIndex(start);
    const latScale = 111320.0;
    final lonScale = 111320.0 * math.cos(point.latitude * math.pi / 180).abs().clamp(0.01, 1.0);
    var bestDistance = double.infinity;
    LatLng? bestPoint;
    for (var i = start; i <= end; i++) {
      final a = _routePoints[i], b = _routePoints[i + 1];
      final ax = (a.longitude - point.longitude) * lonScale, ay = (a.latitude - point.latitude) * latScale;
      final bx = (b.longitude - point.longitude) * lonScale, by = (b.latitude - point.latitude) * latScale;
      final dx = bx - ax, dy = by - ay, lengthSquared = dx * dx + dy * dy;
      final t = lengthSquared < 0.01 ? 0.0 : (-(ax * dx + ay * dy) / lengthSquared).clamp(0.0, 1.0);
      final px = ax + t * dx, py = ay + t * dy;
      final distance = math.sqrt(px * px + py * py);
      if (distance < bestDistance) {
        bestDistance = distance;
        bestPoint = LatLng(point.latitude + py / latScale, point.longitude + px / lonScale);
      }
    }
    return bestDistance <= 40.0 ? (bestPoint ?? point) : (_lastMarkerPoint ?? point);
  }

  void _startBirdFrameLoop() {
    if (_birdFrameLoopActive) return;
    _birdFrameLoopActive = true;
    _scheduleBirdFrame();
  }

  void _scheduleBirdFrame() {
    if (!_birdFrameLoopActive) return;
    _birdFrameCallbackId = SchedulerBinding.instance.scheduleFrameCallback((_) {
      _birdFrameCallbackId = null;
      if (!_birdFrameLoopActive) return;
      unawaited(_renderBirdFrame());
      _scheduleBirdFrame();
    });
  }

  Future<void> _renderBirdFrame() async {
    final controller = _mapController;
    if (!mounted || !_isNavigating || !_birdStyleReady || controller == null || !_mapLoaded ||
        _birdFrameRenderInProgress) return;
    final now = _birdNowMs();
    if (_birdLastFixElapsedMs > 0 && now - _birdLastFixElapsedMs > 5000) {
      _stopBirdFrameLoop();
      return;
    }
    // MapLibre source updates are capped at 20 Hz; the scheduler callback
    // itself may run at display refresh rate.
    if (now - _birdLastSourceUpdateMs < 50) return;
    final estimate = _birdPositionAt(now);
    if (estimate == null) return;
    final point = _snapBirdEstimateToRemainingRoute(estimate);
    _birdFrameRenderInProgress = true;
    try {
      await controller.setGeoJsonSource('bake-navigation-bird-source', {
        'type': 'Feature', 'properties': {'bearing': _birdBearingTo},
        'geometry': {'type': 'Point', 'coordinates': [point.longitude, point.latitude]},
      });
      _birdLastSourceUpdateMs = now;
      _lastMarkerPoint = point;
      if (now - _lastRemainingRouteDrawMs >= 1000 &&
          !_remainingRouteDrawInProgress) {
        _lastRemainingRouteDrawMs = now;
        _remainingRouteDrawInProgress = true;
        unawaited(_drawRouteLine(remainingOnly: true).whenComplete(() {
          _remainingRouteDrawInProgress = false;
        }));
      }
      if (!_cameraFollowPaused && now - _birdLastCameraUpdateMs >= 250) {
        _birdLastCameraUpdateMs = now;
        unawaited(_followBirdCamera(point, _birdBearingTo, _birdSpeedMetersPerSecond));
      }
    } catch (error) {
      debugPrint('BAKE MAPS bird frame failed: $error');
    } finally {
      _birdFrameRenderInProgress = false;
    }
  }

  Future<void> _ensureNavigationBirdLayer() async {
    if (_birdStyleReady) return;
    final pending = _birdLayerSetupFuture;
    if (pending != null) {
      await pending;
      return;
    }
    final setup = _createNavigationBirdLayer();
    _birdLayerSetupFuture = setup;
    try {
      await setup;
    } finally {
      if (identical(_birdLayerSetupFuture, setup)) _birdLayerSetupFuture = null;
    }
  }

  Future<void> _createNavigationBirdLayer() async {
    final controller = _mapController;
    if (controller == null || !_mapLoaded) return;
    final sources = await controller.getSourceIds();
    if (!sources.contains('bake-navigation-bird-source')) {
      await controller.addGeoJsonSource('bake-navigation-bird-source', {
        'type': 'FeatureCollection', 'features': <Map<String, dynamic>>[],
      });
    }
    final layers = await controller.getLayerIds();
    if (!layers.contains('bake-navigation-bird-layer')) {
      await controller.addSymbolLayer(
        'bake-navigation-bird-source', 'bake-navigation-bird-layer',
        const SymbolLayerProperties(
          iconImage: 'bake_navigation_arrow', iconSize: 1.90, iconRotate: 0,
          iconRotationAlignment: 'viewport', iconPitchAlignment: 'viewport',
          iconAnchor: 'center', iconAllowOverlap: true, iconIgnorePlacement: true,
        ),
      );
    }
    _birdStyleReady = true;
  }

  void _stopBirdFrameLoop() {
    _birdFrameLoopActive = false;
    final callbackId = _birdFrameCallbackId;
    if (callbackId != null) SchedulerBinding.instance.cancelFrameCallbackWithId(callbackId);
    _birdFrameCallbackId = null;
  }

  Future<void> _updateNavigationMarker(Position position, {LatLng? forcedPoint}) async {
    final controller = _mapController;
    if (controller == null || !_mapLoaded) return;
    final rawPoint = LatLng(position.latitude, position.longitude);
    var point = forcedPoint ?? (_isNavigating ? _snapPositionToActiveRoute(position) : rawPoint);
    var snappedToRoadGraph = false;
    if (!_isNavigating && forcedPoint == null) {
      try {
        // Load the offline road graph before attempting the idle GPS road lock.
        if (!_isGraphReady) {
          final status = await _routerChannel.invokeMapMethod<String, dynamic>('initRouter');
          _isGraphReady = status?['ready'] == true;
        }
        if (_isGraphReady) {
          final movingHeading = position.speed >= 0.8 &&
              position.heading.isFinite && position.heading >= 0 && position.heading <= 360;
          final snap = await _routerChannel.invokeMapMethod<String, dynamic>(
            'snapToRoad',
            {
              'latitude': position.latitude,
              'longitude': position.longitude,
              'maxDistanceMeters': 40.0,
              // Apply direction filtering only when the real speed reaches its native threshold.
              'bearing': movingHeading ? position.heading : null,
              'speedKmh': movingHeading ? (position.speed * 3.6).clamp(0.0, 250.0) : 0.0,
            },
          );
          final latitude = (snap?['latitude'] as num?)?.toDouble();
          final longitude = (snap?['longitude'] as num?)?.toDouble();
          final distance = (snap?['distanceMeters'] as num?)?.toDouble();
          final bearing = (snap?['bearing'] as num?)?.toDouble();
          if (latitude != null && longitude != null && distance != null &&
              distance.isFinite && distance <= 40.0) {
            point = LatLng(latitude, longitude);
            snappedToRoadGraph = true;
            if (bearing != null && bearing.isFinite) _navigationBearing = bearing;
          }
        }
      } catch (_) {}
      // Never display the raw parking GPS as the vehicle position. If the
      // current fix cannot be matched, retain the last road-locked position.
      if (!snappedToRoadGraph) {
        final lastRoadPoint = _lastMarkerPoint;
        if (lastRoadPoint != null) {
          point = lastRoadPoint;
        } else {
          return;
        }
      }
    }

    final previous = _previousGpsPoint;
    if (!_isNavigating && !snappedToRoadGraph) {
      if (position.speed > 0.8 && position.heading.isFinite) {
        _navigationBearing = position.heading;
      } else if (previous != null &&
          Geolocator.distanceBetween(previous.latitude, previous.longitude,
              rawPoint.latitude, rawPoint.longitude) > 2) {
        _navigationBearing = _bearingBetween(previous, rawPoint);
      }
    }
    _previousGpsPoint = rawPoint;

    if (_isNavigating && forcedPoint == null && _lastMarkerPoint != null) {
      // A live GPS fix only resets the prediction anchor; it must not teleport
      // the visible symbol to the raw fix. The frame loop renders the corrected estimate.
      _acceptBirdGpsFix(position, point);
      return;
    }

    // One marker implementation for idle, route preview and active navigation:
    // the same GeoJSON source + SymbolLayer used by BAKE Taxi Driver.
    await _ensureNavigationBirdLayer();
    if (!_birdStyleReady) return;
    await controller.setGeoJsonSource('bake-navigation-bird-source', {
      'type': 'Feature',
      'properties': {'bearing': _navigationBearing},
      'geometry': {'type': 'Point', 'coordinates': [point.longitude, point.latitude]},
    });

    if (forcedPoint != null || _lastMarkerPoint == null || !_isNavigating) {
      _stopBirdFrameLoop();
      _lastMarkerPoint = point;
      _birdGpsAnchor = point;
      _birdLastFixElapsedMs = _birdNowMs();
      _birdRouteSegmentIndex = 0;
      return;
    }

    _acceptBirdGpsFix(position, point);
  }

  Future<void> _registerNavigationArrow() async {
    final controller = _mapController;
    if (controller == null) return;
    const size = 64.0;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    final path = ui.Path()
      ..moveTo(32, 3)
      ..quadraticBezierTo(38, 20, 55, 57)
      ..lineTo(32, 46)
      ..lineTo(9, 57)
      ..quadraticBezierTo(26, 20, 32, 3)
      ..close();
    canvas.drawPath(path, ui.Paint()
      ..color = const ui.Color(0xFFFFFFFF)
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = 14
      ..strokeJoin = ui.StrokeJoin.round);
    canvas.drawPath(path, ui.Paint()
      ..color = const ui.Color(0xFF061B3A)
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = 8
      ..strokeJoin = ui.StrokeJoin.round);
    canvas.drawPath(path, ui.Paint()
      ..color = const ui.Color(0xFF123F78)
      ..style = ui.PaintingStyle.fill);
    final highlight = ui.Path()
      ..moveTo(32, 12)
      ..lineTo(32, 39)
      ..lineTo(45, 48)
      ..close();
    canvas.drawPath(highlight, ui.Paint()
      ..color = const ui.Color(0xFF285B96)
      ..style = ui.PaintingStyle.fill);
    final picture = recorder.endRecording();
    final image = await picture.toImage(size.toInt(), size.toInt());
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    picture.dispose();
    image.dispose();
    if (data != null) {
      await controller.addImage('bake_navigation_arrow', data.buffer.asUint8List());
    }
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

  void _scheduleAddressAutocomplete(String value) {
    _addressSearchDebounce?.cancel();
    final query = value.trim();
    if (query.length < 3) {
      setState(() {
        _addressResults = [];
        _isSearchingAddress = false;
      });
      return;
    }
    _addressSearchDebounce = Timer(const Duration(milliseconds: 500), () {
      if (!mounted || _searchController.text.trim() != query) return;
      if (_isSearchingAddress) {
        _scheduleAddressAutocomplete(query);
        return;
      }
      _searchAddress(keepFocus: true);
    });
  }

  Future<void> _searchAddress({bool keepFocus = false}) async {
    final query = _searchController.text.trim();
    if (query.length < 3 || _isSearchingAddress) return;
    if (!keepFocus) FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _isSearchingAddress = true);
    await _loadSharedEdits();
    await _loadGeocoderGeoJson();
    final manualAndGeoJsonResults = _localAddressResults(query);
    List<Map<String, dynamic>> offlineResults = [];
    try {
      offlineResults = await BakeOfflineGeocoder.instance.search(
        query,
        userLat: _currentPosition?.latitude,
        userLon: _currentPosition?.longitude,
        limit: 40,
      );
    } catch (_) {}
    final localResults = <Map<String, dynamic>>[
      ...manualAndGeoJsonResults,
      ...offlineResults,
    ];
    if (!mounted) return;
    if (localResults.isNotEmpty) {
      if (mounted) setState(() {
        _addressResults = localResults;
        _isSearchingAddress = false;
      });
      return;
    }
    final photonQuery = _normalizeMicrodistrictQuery(query);
    setState(() => _addressResults = []);
    if (!await _hasInternetAccess()) {
      if (mounted) setState(() => _isSearchingAddress = false);
      return;
    }
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
    try {
      var merged = <Map<String, dynamic>>[];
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
      final localMatches = merged.where((item) => item['properties'] is Map && (item['properties'] as Map)['local'] == true).toList();
      final externalMatches = merged.where((item) => item['properties'] is! Map || (item['properties'] as Map)['local'] != true).toList()
        ..sort((a, b) => _distanceToFeature(a).compareTo(_distanceToFeature(b)));
      setState(() => _addressResults = [...localMatches, ...externalMatches.take(30)]);
      if (merged.isEmpty) _showMessage('Адрес не найден. Уточните улицу и номер дома.');
    } catch (error) {
      if (mounted) {
        setState(() => _addressResults = localResults);
        if (localResults.isEmpty) _showMessage('Поиск адреса недоступен: $error');
      }
    } finally {
      client.close(force: true);
      if (mounted) {
        setState(() => _isSearchingAddress = false);
        final latestQuery = _searchController.text.trim();
        if (latestQuery.length >= 3 && latestQuery != query) {
          _scheduleAddressAutocomplete(latestQuery);
        }
      }
    }
  }

  String _addressLabel(Map<String, dynamic> feature) {
    final p = feature['properties'] as Map<String, dynamic>? ?? {};
    final displayTitle = (p['display_title'] ?? '').toString().trim();
    if (displayTitle.isNotEmpty) return displayTitle;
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

  String _tappedStreetLabel(Map<String, dynamic> properties) {
    final displayTitle = (properties['display_title'] ?? '').toString().trim();
    if (displayTitle.isNotEmpty) return displayTitle;
    final address = properties['address'] is Map
        ? properties['address'] as Map<String, dynamic>
        : properties;
    final street = (address['street'] ?? address['road'] ?? properties['name'] ?? '').toString().trim();
    final house = (address['housenumber'] ?? address['house_number'] ?? '').toString().trim();
    final district = (address['district'] ?? address['suburb'] ?? address['neighbourhood'] ?? '').toString().trim();
    final city = (address['city'] ?? address['town'] ?? address['village'] ?? '').toString().trim();
    return [street, house, district, city]
        .where((value) => value.isNotEmpty)
        .toSet()
        .join(', ');
  }

  Map<String, dynamic>? _nearestGeometryMatch(dynamic geometry, LatLng point) {
    if (geometry is! Map) return null;
    final type = geometry['type']?.toString() ?? '';
    final coordinates = geometry['coordinates'];
    final longitudeScale = 111320.0 *
        math.cos(point.latitude * math.pi / 180).abs().clamp(0.01, 1.0);
    const latitudeScale = 110540.0;
    var bestDistance = double.infinity;
    List<double>? bestCoordinates;

    bool isPosition(dynamic value) =>
        value is List && value.length >= 2 && value[0] is num && value[1] is num;

    List<List<double>> positions(dynamic value) {
      if (value is! List) return [];
      return value.where(isPosition).map((item) => <double>[
        (item[0] as num).toDouble(),
        (item[1] as num).toDouble(),
      ]).toList();
    }

    void considerPoint(dynamic value) {
      if (!isPosition(value)) return;
      final longitude = (value[0] as num).toDouble();
      final latitude = (value[1] as num).toDouble();
      final dx = (longitude - point.longitude) * longitudeScale;
      final dy = (latitude - point.latitude) * latitudeScale;
      final distance = math.sqrt(dx * dx + dy * dy);
      if (distance < bestDistance) {
        bestDistance = distance;
        bestCoordinates = [longitude, latitude];
      }
    }

    void considerLine(dynamic value) {
      final line = positions(value);
      if (line.isEmpty) return;
      if (line.length == 1) {
        considerPoint(line.first);
        return;
      }
      for (var i = 0; i < line.length - 1; i++) {
        final a = line[i];
        final b = line[i + 1];
        final ax = (a[0] - point.longitude) * longitudeScale;
        final ay = (a[1] - point.latitude) * latitudeScale;
        final bx = (b[0] - point.longitude) * longitudeScale;
        final by = (b[1] - point.latitude) * latitudeScale;
        final dx = bx - ax;
        final dy = by - ay;
        final lengthSquared = dx * dx + dy * dy;
        final t = lengthSquared < 0.0001
            ? 0.0
            : (-(ax * dx + ay * dy) / lengthSquared).clamp(0.0, 1.0);
        final projectedX = ax + t * dx;
        final projectedY = ay + t * dy;
        final distance = math.sqrt(
          projectedX * projectedX + projectedY * projectedY,
        );
        if (distance < bestDistance) {
          bestDistance = distance;
          bestCoordinates = [
            point.longitude + projectedX / longitudeScale,
            point.latitude + projectedY / latitudeScale,
          ];
        }
      }
    }

    bool pointInsideRing(List<List<double>> ring) {
      if (ring.length < 3) return false;
      var inside = false;
      for (var i = 0, j = ring.length - 1; i < ring.length; j = i++) {
        final xi = ring[i][0], yi = ring[i][1];
        final xj = ring[j][0], yj = ring[j][1];
        if (((yi > point.latitude) != (yj > point.latitude)) &&
            point.longitude < (xj - xi) * (point.latitude - yi) / (yj - yi) + xi) {
          inside = !inside;
        }
      }
      return inside;
    }

    void considerPolygon(dynamic value) {
      if (value is! List || value.isEmpty) return;
      final rings = value.whereType<List>().map(positions)
          .where((ring) => ring.length >= 2).toList();
      if (rings.isEmpty) return;
      for (final ring in rings) {
        considerLine(ring);
      }
      final insideOuter = pointInsideRing(rings.first);
      final insideHole = rings.skip(1).any(pointInsideRing);
      if (insideOuter && !insideHole) {
        bestDistance = 0;
        bestCoordinates = [point.longitude, point.latitude];
      }
    }

    switch (type) {
      case 'Point':
        considerPoint(coordinates);
        break;
      case 'MultiPoint':
        if (coordinates is List) {
          for (final item in coordinates) {
            considerPoint(item);
          }
        }
        break;
      case 'LineString':
        considerLine(coordinates);
        break;
      case 'MultiLineString':
        if (coordinates is List) {
          for (final line in coordinates) {
            considerLine(line);
          }
        }
        break;
      case 'Polygon':
        considerPolygon(coordinates);
        break;
      case 'MultiPolygon':
        if (coordinates is List) {
          for (final polygon in coordinates) {
            considerPolygon(polygon);
          }
        }
        break;
      case 'GeometryCollection':
        final geometries = geometry['geometries'];
        if (geometries is List) {
          for (final child in geometries) {
            final match = _nearestGeometryMatch(child, point);
            final distance = (match?['distance_m'] as num?)?.toDouble() ??
                double.infinity;
            if (distance < bestDistance) {
              bestDistance = distance;
              bestCoordinates = (match?['coordinates'] as List?)?.cast<double>();
            }
          }
        }
        break;
    }

    if (bestCoordinates == null || !bestDistance.isFinite) return null;
    return {
      'distance_m': bestDistance,
      'coordinates': bestCoordinates,
    };
  }

  Map<String, dynamic>? _localAddressAtPoint(LatLng point, {required bool exactOnly}) {
    Map<String, dynamic>? nearest;
    var nearestDistance = exactOnly ? 60.0 : 250.0;
    var nearestPriority = -1;
    final candidates = <Map<String, dynamic>>[..._sharedFeatures, ..._bundledGeocoderFeatures];
    for (final feature in candidates) {
      final properties = feature['properties'];
      if (properties is! Map) continue;
      final kind = (properties['kind'] ?? properties['class'] ?? '').toString().toLowerCase();
      final hasNumber = [
        properties['number'], properties['housenumber'], properties['house_number'],
      ].any((value) => value != null && value.toString().trim().isNotEmpty);
      final isPoi = const {'poi', 'school', 'hospital', 'clinic', 'mosque', 'market', 'mall', 'shop', 'government', 'council'}
          .contains(kind) || properties['amenity'] != null || properties['shop'] != null;
      final isExact = hasNumber || kind == 'house_number' || kind == 'house' || isPoi;
      final isFallback = const {'street', 'road', 'suburb', 'neighbourhood', 'neighborhood', 'quarter'}
          .contains(kind) || properties['highway'] != null;
      if (exactOnly ? !isExact : (!isFallback || isExact)) continue;

      final match = _nearestGeometryMatch(feature['geometry'], point);
      if (match == null) continue;
      final coordinates = (match['coordinates'] as List).cast<double>();
      final distance = (match['distance_m'] as num).toDouble();
      final isRoad = kind == 'street' || kind == 'road' || properties['highway'] != null;
      final priority = exactOnly ? 1 : (isRoad ? 1 : 0);
      if (priority < nearestPriority ||
          (priority == nearestPriority && distance > nearestDistance)) continue;

      final localProperties = Map<String, dynamic>.from(properties);
      localProperties['name'] ??= localProperties['name:ru'] ?? localProperties['name:kk'];
      localProperties['housenumber'] ??= localProperties['number'] ?? localProperties['house_number'];
      localProperties['distance_m'] = distance;
      localProperties['local'] = true;
      localProperties['source'] ??= 'BAKE ADMIN / GeoJSON';
      if (_tappedStreetLabel(localProperties).isEmpty) continue;
      nearestPriority = priority;
      nearestDistance = distance;
      nearest = {
        'type': 'Feature',
        'properties': localProperties,
        'geometry': {'type': 'Point', 'coordinates': coordinates},
      };
    }
    return nearest;
  }

  Future<String?> _resolveTappedStreet(LatLng point) async {
    await _loadGeocoderGeoJson();
    final hasInternet = await _hasInternetAccess();
    if (!hasInternet) {
    Map<String, dynamic>? offline;
    try {
      offline = await BakeOfflineGeocoder.instance.reverseGeocode(point.latitude, point.longitude);
    } catch (_) {}
    if (offline != null) {
      final kind = ((offline['properties'] as Map<String, dynamic>)['kind'] ?? '').toString().toLowerCase();
      if (kind == 'street' || kind == 'road') {
        return _tappedStreetLabel(offline['properties'] as Map<String, dynamic>);
      }
    }
    final localFallback = _localAddressAtPoint(point, exactOnly: false);
    if (localFallback != null) {
      final localProperties = localFallback['properties'] as Map<String, dynamic>;
      final localKind = (localProperties['kind'] ?? localProperties['class'] ?? '')
          .toString().toLowerCase();
      final localIsArea = const {
        'suburb', 'neighbourhood', 'neighborhood', 'quarter',
      }.contains(localKind);
      if (offline != null) {
        final offlineProperties = offline['properties'] as Map<String, dynamic>;
        final offlineKind = (offlineProperties['kind'] ?? '').toString().toLowerCase();
        final offlineIsStreet = offlineKind == 'street' || offlineKind == 'road';
        final localDistance = (localProperties['distance_m'] as num?)?.toDouble() ??
            double.infinity;
        final offlineDistance = (offlineProperties['distance_m'] as num?)?.toDouble() ??
            double.infinity;
        if (offlineIsStreet && (localIsArea || offlineDistance <= localDistance)) {
          final offlineLabel = _tappedStreetLabel(offlineProperties);
          if (offlineLabel.isNotEmpty) return offlineLabel;
        }
      }
      return _tappedStreetLabel(localProperties);
    }
    final localExact = _localAddressAtPoint(point, exactOnly: true);
    if (localExact != null) {
      return _tappedStreetLabel(localExact['properties'] as Map<String, dynamic>);
    }
    if (offline != null) {
      return _tappedStreetLabel(offline['properties'] as Map<String, dynamic>);
    }
    }
    if (!hasInternet) return null;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    final lat = point.latitude.toString();
    final lon = point.longitude.toString();
    try {
      // 1. Photon: primary reverse-geocoder.
      try {
        final uri = Uri.https('photon.komoot.io', '/reverse/', {
          'lat': lat, 'lon': lon, 'lang': 'ru',
        });
        final request = await client.getUrl(uri).timeout(const Duration(seconds: 8));
        request.headers.set(HttpHeaders.userAgentHeader, 'BAKE-MAPS/1.0');
        request.headers.set(HttpHeaders.acceptLanguageHeader, 'ru,kk,en;q=0.8');
        final response = await request.close().timeout(const Duration(seconds: 8));
        if (response.statusCode == HttpStatus.ok) {
          final data = jsonDecode(await response.transform(utf8.decoder).join())
              as Map<String, dynamic>;
          final features = data['features'] as List<dynamic>? ?? [];
          Map<String, dynamic>? nearestRoad;
          var nearestRoadDistance = double.infinity;
          for (final item in features.whereType<Map<String, dynamic>>()) {
            final properties = item['properties'] as Map<String, dynamic>? ?? {};
            final osmKey = (properties['osm_key'] ?? '').toString().toLowerCase();
            final kind = (properties['kind'] ?? properties['type'] ?? '').toString().toLowerCase();
            final isRoad = osmKey == 'highway' || kind == 'street' || kind == 'road';
            if (!isRoad) continue;
            final match = _nearestGeometryMatch(item['geometry'], point);
            if (match == null) continue;
            final distance = (match['distance_m'] as num).toDouble();
            if (distance < nearestRoadDistance) {
              nearestRoadDistance = distance;
              nearestRoad = properties;
            }
          }
          if (nearestRoad != null) {
            final label = _tappedStreetLabel(nearestRoad);
            if (label.isNotEmpty) return label;
          }
        }
      } catch (_) {}

      // 2. Overpass: find a named road close to the exact tapped coordinates.
      try {
        final query = '[out:json][timeout:8];way(around:60,$lat,$lon)["highway"]["name"];out tags geom;';
        final uri = Uri.https('overpass-api.de', '/api/interpreter');
        final request = await client.postUrl(uri).timeout(const Duration(seconds: 8));
        request.headers.set(HttpHeaders.userAgentHeader, 'BAKE-MAPS/1.0');
        request.headers.contentType = ContentType.text;
        request.write(query);
        final response = await request.close().timeout(const Duration(seconds: 10));
        if (response.statusCode == HttpStatus.ok) {
          final data = jsonDecode(await response.transform(utf8.decoder).join())
              as Map<String, dynamic>;
          final elements = data['elements'] as List<dynamic>? ?? [];
          Map<String, dynamic>? nearest;
          var nearestDistance = double.infinity;
          for (final item in elements.whereType<Map<String, dynamic>>()) {
            final tags = item['tags'] as Map<String, dynamic>? ?? {};
            final name = (tags['name'] ?? '').toString().trim();
            final geometry = item['geometry'] as List<dynamic>? ?? [];
            if (name.isEmpty || geometry.length < 2) continue;
            final coordinates = geometry.whereType<Map<String, dynamic>>()
                .map((node) => <double>[
                  (node['lon'] as num).toDouble(),
                  (node['lat'] as num).toDouble(),
                ]).toList();
            final match = _nearestGeometryMatch(
              {'type': 'LineString', 'coordinates': coordinates},
              point,
            );
            if (match == null) continue;
            final distance = (match['distance_m'] as num).toDouble();
            if (distance < nearestDistance) {
              nearestDistance = distance;
              nearest = Map<String, dynamic>.from(tags);
            }
          }
          if (nearest != null) {
            final label = _tappedStreetLabel(nearest);
            if (label.isNotEmpty) return label;
          }
        }
      } catch (_) {}

      // 3. Nominatim: final fallback.
      try {
        final uri = Uri.https('nominatim.openstreetmap.org', '/reverse', {
          'lat': lat,
          'lon': lon,
          'format': 'jsonv2',
          'addressdetails': '1',
          'zoom': '18',
          'accept-language': 'ru,kk,en',
        });
        final request = await client.getUrl(uri).timeout(const Duration(seconds: 8));
        request.headers.set(HttpHeaders.userAgentHeader, 'BAKE-MAPS/1.0 (reverse geocoding)');
        request.headers.set(HttpHeaders.acceptLanguageHeader, 'ru,kk,en;q=0.8');
        final response = await request.close().timeout(const Duration(seconds: 10));
        if (response.statusCode == HttpStatus.ok) {
          final data = jsonDecode(await response.transform(utf8.decoder).join())
              as Map<String, dynamic>;
          final label = _tappedStreetLabel(
            data['address'] as Map<String, dynamic>? ?? {},
          );
          if (label.isNotEmpty) return label;
        }
      } catch (_) {}
      return null;
    } finally {
      client.close(force: true);
    }
  }

  void _startDestinationPicking() {
    if (_selectedPoint == null || _isNavigating || _isBuildingRoute) return;
    _rebuildRouteAfterDestinationMove = _routePoints.length > 1;
    setState(() {
      _isPickingDestination = true;
      _pendingDestinationPoint = _selectedPoint;
    });
    _drawUserLocation();
  }

  Future<void> _cancelDestinationPicking() async {
    final originalPoint = _selectedPoint;
    setState(() {
      _isPickingDestination = false;
      _pendingDestinationPoint = null;
    });
    await _drawUserLocation();
    if (originalPoint != null) {
      await _mapController?.animateCamera(CameraUpdate.newCameraPosition(
        CameraPosition(target: originalPoint, zoom: _currentZoom < 16 ? 17 : _currentZoom),
      ));
    }
  }

  Future<void> _confirmDestinationPicking() async {
    final controller = _mapController;
    if (controller == null) return;
    await controller.waitUntilMapIsIdleAfterMovement();
    if (!mounted || !_isPickingDestination) return;
    final camera = await controller.queryCameraPosition();
    final point = camera?.target ?? _pendingDestinationPoint;
    if (point == null) {
      _showMessage('Не удалось определить новую точку. Передвиньте карту ещё раз.');
      return;
    }
    final rebuildRoute = _rebuildRouteAfterDestinationMove;
    setState(() {
      _isPickingDestination = false;
      _pendingDestinationPoint = null;
      _rebuildRouteAfterDestinationMove = false;
    });
    await _showSelectedPoint(point);
    if (rebuildRoute && mounted) await _buildRoute();
  }

  Future<void> _showSelectedPoint(LatLng point, {String? address}) async {
    if (!mounted) return;
    _routeRequestId++;
    _stopBirdFrameLoop();
    _stopBirdMotionFusion();
    _routeAlternatives = [];
    _selectedRouteIndex = 0;
    await _setBirdViewportPadding(false);
    await _clearRouteLine();
    final controller = _mapController;
    if (controller != null && _mapLoaded) {
      try {
        final ids = await controller.getSourceIds();
        if (ids.contains('bake-navigation-bird-source')) {
          await controller.setGeoJsonSource('bake-navigation-bird-source', {
            'type': 'FeatureCollection', 'features': <Map<String, dynamic>>[],
          });
        }
      } catch (_) {}
    }
    setState(() {
      _selectedPoint = point;
      _selectedAddress = address ?? 'Определяем адрес…';
      _routeDistanceKm = null;
      _routeDurationMinutes = null;
      _routePoints = [];
      _destinationRoadPoint = null;
      _navigationSteps = [];
      _isNavigating = false;
      _navigationInstruction = '';
      _navigationRoadName = '';
      _navigationStepIndex = 0;
      _routeProgressIndex = 0;
      _isBuildingRoute = false;
      _isRerouting = false;
      _isResolvingPoint = address == null;
    });
    await _mapController?.animateCamera(
      CameraUpdate.newCameraPosition(CameraPosition(target: point, zoom: 17)),
    );
    await _drawUserLocation();
    if (address != null) return;
    final label = await _resolveTappedStreet(point);
    if (!mounted) return;
    setState(() {
      _selectedAddress = label ?? 'Улица не найдена рядом с точкой';
      _isResolvingPoint = false;
    });
  }

  String _maneuverInstruction(Map<String, dynamic> step) {
    final maneuver = step['maneuver'] as Map<String, dynamic>? ?? {};
    final type = (maneuver['type'] ?? '').toString();
    final modifier = (maneuver['modifier'] ?? '').toString();
    final name = (step['name'] ?? '').toString().trim();
    final exit = maneuver['exit'];
    String direction;
    switch (modifier) {
      case 'left': direction = 'налево'; break;
      case 'right': direction = 'направо'; break;
      case 'slight left': direction = 'плавно налево'; break;
      case 'slight right': direction = 'плавно направо'; break;
      case 'sharp left': direction = 'резко налево'; break;
      case 'sharp right': direction = 'резко направо'; break;
      case 'uturn': direction = 'развернитесь'; break;
      default: direction = 'прямо';
    }
    String instruction;
    switch (type) {
      case 'depart': instruction = 'Начните движение'; break;
      case 'arrive': instruction = 'Вы прибыли в пункт назначения'; break;
      case 'turn':
      case 'end of road':
      case 'fork':
      case 'merge':
      case 'on ramp':
      case 'off ramp':
        instruction = direction == 'прямо' ? 'Продолжайте движение прямо' : 'Поверните $direction';
        break;
      case 'roundabout':
      case 'rotary':
      case 'roundabout turn':
        instruction = exit is num ? 'На круговом движении используйте ${exit.toInt()}-й съезд' : 'На круговом движении поверните';
        break;
      case 'new name':
      case 'continue':
      case 'notification': instruction = 'Продолжайте движение'; break;
      default: instruction = 'Продолжайте движение';
    }
    if (name.isNotEmpty && type != 'arrive' && type != 'depart') {
      instruction = '$instruction по улице $name';
    }
    return instruction;
  }

  Future<void> _clearRouteLine() async {
    final controller = _mapController;
    if (controller == null || !_mapLoaded) return;
    final sourceIds = await controller.getSourceIds();
    for (final sourceId in ['bake-active-route-source', 'bake-alternative-routes-source']) {
      if (sourceIds.contains(sourceId)) {
        await controller.setGeoJsonSource(sourceId, {
          'type': 'FeatureCollection',
          'features': <Map<String, dynamic>>[],
        });
      }
    }
  }

  Future<void> _drawAlternativeRouteLines() async {
    final controller = _mapController;
    if (controller == null || !_mapLoaded || _routeAlternatives.length < 2) return;
    const sourceId = 'bake-alternative-routes-source';
    final sourceIds = await controller.getSourceIds();
    if (!sourceIds.contains(sourceId)) {
      await controller.addGeoJsonSource(sourceId, {
        'type': 'FeatureCollection',
        'features': <Map<String, dynamic>>[],
      });
    }
    final layerIds = await controller.getLayerIds();
    if (!layerIds.contains('bake-alternative-routes-line')) {
      await controller.addLineLayer(
        sourceId,
        'bake-alternative-routes-line',
        const LineLayerProperties(
          lineColor: '#8492A6', lineWidth: 7, lineOpacity: 0.82,
          lineCap: 'round', lineJoin: 'round',
        ),
        belowLayerId: layerIds.contains('road-labels') ? 'road-labels' : null,
      );
    }
    final features = <Map<String, dynamic>>[];
    for (var index = 1; index < _routeAlternatives.length; index++) {
      final points = _routeAlternatives[index]['points'] as List<LatLng>;
      if (points.length < 2) continue;
      features.add({
        'type': 'Feature',
        'properties': {'kind': 'alternative', 'routeIndex': index},
        'geometry': {
          'type': 'LineString',
          'coordinates': points.map((point) => [point.longitude, point.latitude]).toList(),
        },
      });
    }
    await controller.setGeoJsonSource(sourceId, {
      'type': 'FeatureCollection', 'features': features,
    });
  }

  Future<void> _selectRouteAlternative(int index) async {
    if (_isNavigating || _isBuildingRoute || index < 0 || index >= _routeAlternatives.length) return;
    final option = _routeAlternatives[index];
    final points = option['points'] as List<LatLng>;
    final steps = option['steps'] as List<Map<String, dynamic>>;
    if (points.length < 2) return;
    setState(() {
      _selectedRouteIndex = index;
      _routePoints = points;
      _navigationSteps = steps;
      _navigationStepIndex = steps.length > 1 ? 1 : 0;
      _routeProgressIndex = 0;
      _birdRouteSegmentIndex = 0;
      _navigationBearing = _bearingBetween(points[0], points[1]);
      _routeDistanceKm = (option['distanceMeters'] as num).toDouble() / 1000;
      _routeDurationMinutes = (option['durationSeconds'] as num).toDouble() / 60;
      final snapDistance = (option['endSnapDistanceMeters'] as num?)?.toDouble();
      _destinationRoadPoint = snapDistance != null && snapDistance <= 180.0 ? points.last : null;
    });
    await _drawRouteLine();
    await _fitRoutePreview(points);
  }

  Future<void> _fitRoutePreview(List<LatLng> points) async {
    final controller = _mapController;
    if (controller == null || !_mapLoaded || points.length < 2) return;
    var south = points.first.latitude;
    var north = points.first.latitude;
    var west = points.first.longitude;
    var east = points.first.longitude;
    for (final point in points.skip(1)) {
      south = math.min(south, point.latitude);
      north = math.max(north, point.latitude);
      west = math.min(west, point.longitude);
      east = math.max(east, point.longitude);
    }
    if ((north - south).abs() < 0.00008) { south -= 0.00004; north += 0.00004; }
    if ((east - west).abs() < 0.00008) { west -= 0.00004; east += 0.00004; }
    await _setBirdViewportPadding(false);
    _cameraFollowInProgress = true;
    try {
      await controller.animateCamera(
        CameraUpdate.newLatLngBounds(
          LatLngBounds(
            southwest: LatLng(south, west),
            northeast: LatLng(north, east),
          ),
          left: 28, top: 154, right: 76, bottom: 178,
        ),
        duration: const Duration(milliseconds: 650),
      );
    } finally {
      _cameraFollowInProgress = false;
    }
  }

  Future<void> _drawRouteLine({int? requestId, bool remainingOnly = false}) async {
    final controller = _mapController;
    if (controller == null || !_mapLoaded || _routePoints.length < 2) return;

    const sourceId = 'bake-active-route-source';
    final sourceIds = await controller.getSourceIds();
    if (!sourceIds.contains(sourceId)) {
      await controller.addGeoJsonSource(sourceId, {
        'type': 'FeatureCollection',
        'features': <Map<String, dynamic>>[],
      });
    }

    final layerIds = await controller.getLayerIds();
    final belowLabels = layerIds.contains('road-labels') ? 'road-labels' : null;
    if (!layerIds.contains('bake-active-route-casing')) {
      await controller.addLineLayer(
        sourceId,
        'bake-active-route-casing',
        const LineLayerProperties(
          lineColor: '#075B35',
          lineWidth: 16,
          lineOpacity: 0.98,
          lineCap: 'round',
          lineJoin: 'round',
        ),
        belowLayerId: belowLabels,
        filter: ['==', ['get', 'kind'], 'route'],
      );
    }
    if (!layerIds.contains('bake-active-route-access-casing')) {
      await controller.addLineLayer(
        sourceId,
        'bake-active-route-access-casing',
        const LineLayerProperties(
          lineColor: '#075B35',
          lineWidth: 8,
          lineOpacity: 1,
          lineCap: 'round',
          lineJoin: 'round',
        ),
        belowLayerId: belowLabels,
        filter: ['==', ['get', 'kind'], 'access'],
      );
    }
    if (!layerIds.contains('bake-active-route-core')) {
      await controller.addLineLayer(
        sourceId,
        'bake-active-route-core',
        const LineLayerProperties(
          lineColor: '#28C76F',
          lineWidth: 11,
          lineOpacity: 1,
          lineCap: 'round',
          lineJoin: 'round',
        ),
        belowLayerId: belowLabels,
        filter: ['==', ['get', 'kind'], 'route'],
      );
    }
    if (!layerIds.contains('bake-active-route-access-core')) {
      await controller.addLineLayer(
        sourceId,
        'bake-active-route-access-core',
        const LineLayerProperties(
          lineColor: '#F2C94C',
          lineWidth: 4,
          lineOpacity: 1,
          lineCap: 'round',
          lineJoin: 'round',
        ),
        belowLayerId: belowLabels,
        filter: ['==', ['get', 'kind'], 'access'],
      );
    }

    final routeCoordinates = remainingOnly && _isNavigating
        ? <LatLng>[
            if (_lastMarkerPoint != null) _lastMarkerPoint!,
            ..._routePoints.skip((_birdRouteSegmentIndex + 1).clamp(0, _routePoints.length).toInt()),
          ]
        : _routePoints;
    if (routeCoordinates.length < 2) return;
    final features = <Map<String, dynamic>>[
      {
        'type': 'Feature',
        'properties': {'kind': 'route'},
        'geometry': {
          'type': 'LineString',
          'coordinates': routeCoordinates.map((point) => [
            point.longitude,
            point.latitude,
          ]).toList(),
        },
      },
    ];

    // Keep the existing short dashed access strip and its exact coordinates.
    final roadPoint = _destinationRoadPoint;
    final destination = _selectedPoint;
    if (roadPoint != null && destination != null) {
      final distance = Geolocator.distanceBetween(
        roadPoint.latitude, roadPoint.longitude,
        destination.latitude, destination.longitude,
      );
      if (distance >= 1.5 && distance <= 180.0) {
        const dashMeters = 4.0;
        const periodMeters = 7.0;
        final count = (distance / periodMeters).ceil();
        for (var i = 0; i < count; i++) {
          final fromMeters = i * periodMeters;
          final toMeters = math.min(fromMeters + dashMeters, distance);
          if (toMeters <= fromMeters) continue;
          LatLng at(double meters) {
            final t = (meters / distance).clamp(0.0, 1.0);
            return LatLng(
              roadPoint.latitude + (destination.latitude - roadPoint.latitude) * t,
              roadPoint.longitude + (destination.longitude - roadPoint.longitude) * t,
            );
          }
          final from = at(fromMeters);
          final to = at(toMeters);
          features.add({
            'type': 'Feature',
            'properties': {'kind': 'access'},
            'geometry': {
              'type': 'LineString',
              'coordinates': [
                [from.longitude, from.latitude],
                [to.longitude, to.latitude],
              ],
            },
          });
        }
      }
    }

    if (requestId != null && (requestId != _routeRequestId || _selectedPoint == null)) return;
    await controller.setGeoJsonSource(sourceId, {
      'type': 'FeatureCollection',
      'features': features,
    });
  }

  Future<void> _buildRoute({bool reroute = false}) async {
    final destination = _selectedPoint;
    if (destination == null || _isBuildingRoute) return;
    final requestId = ++_routeRequestId;
    if (_currentPosition == null) await _initializeLocation();
    if (!mounted || requestId != _routeRequestId || _selectedPoint == null) return;
    final origin = _currentPosition;
    if (origin == null) {
      if (!reroute) _showMessage('Для построения маршрута включите GPS.');
      return;
    }
    setState(() {
      _isBuildingRoute = true;
      if (!reroute) {
        _routeDistanceKm = null;
        _routeDurationMinutes = null;
      } else {
        _isRerouting = true;
      }
    });
    try {
      if (!_isGraphReady) {
        final status = await _routerChannel.invokeMapMethod<String, dynamic>('initRouter');
        if (!mounted || requestId != _routeRequestId || _selectedPoint == null) return;
        _isGraphReady = status?['ready'] == true;
      }
      if (!_isGraphReady) {
        _showMessage('Нажмите «Загрузить граф (.bri)» внизу справа');
        return;
      }
      // CompactGraphRouter.buildRoute performs the authoritative road-edge snap
      // and returns that projected road coordinate as the first route point.
      final result = await _routerChannel.invokeMapMethod<String, dynamic>(
        reroute ? 'buildRoute' : 'buildRouteAlternatives',
        {
          'startLat': origin.latitude, 'startLon': origin.longitude,
          'endLat': destination.latitude, 'endLon': destination.longitude,
          'startBearing': origin.heading.isFinite && origin.speed >= 0.8 ? origin.heading : null,
          'startSpeedKmh': (origin.speed * 3.6).clamp(0.0, 250.0),
        },
      );
      if (!mounted || requestId != _routeRequestId || _selectedPoint == null) return;
      if (result == null) throw Exception('Локальный маршрутизатор не вернул маршрут');
      final rawRoutes = reroute ? <dynamic>[result] : (result['routes'] as List<dynamic>? ?? []);
      final alternatives = rawRoutes.map((value) {
        final route = Map<String, dynamic>.from(value as Map);
        final rawPoints = route['points'] as List<dynamic>? ?? [];
        final points = rawPoints.map((value) {
          final pair = value as List<dynamic>;
          return LatLng((pair[0] as num).toDouble(), (pair[1] as num).toDouble());
        }).toList();
        final rawSteps = route['steps'] as List<dynamic>? ?? [];
        final steps = rawSteps.map((value) {
          final step = Map<String, dynamic>.from(value as Map);
          step['instruction'] = (step['instruction'] ?? _maneuverInstruction(step)).toString();
          return step;
        }).toList();
        return <String, dynamic>{
          'points': points, 'steps': steps,
          'distanceMeters': (route['distanceMeters'] as num?) ?? 0,
          'durationSeconds': (route['durationSeconds'] as num?) ?? 0,
          'endSnapDistanceMeters': route['endSnapDistanceMeters'],
        };
      }).where((route) => (route['points'] as List<LatLng>).length >= 2).toList();
      if (alternatives.isEmpty) throw Exception('Маршрут содержит недостаточно точек');
      _routeAlternatives = alternatives;
      _selectedRouteIndex = 0;
      final selectedRoute = alternatives.first;
      final points = selectedRoute['points'] as List<LatLng>;
      final steps = selectedRoute['steps'] as List<Map<String, dynamic>>;
      _routePoints = points;
      _routeProgressIndex = 0;
      _birdRouteSegmentIndex = 0;
      // Preview framing fits the complete selected route into the map area.
      _navigationBearing = _bearingBetween(points.first, points[1]);

      // Use the router's exact snapped start coordinate for the bird too.
      await _updateNavigationMarker(origin, forcedPoint: points.first);
      final snapDistance = (selectedRoute['endSnapDistanceMeters'] as num?)?.toDouble();
      _destinationRoadPoint = snapDistance != null && snapDistance <= 180.0 ? points.last : null;
      _navigationSteps = steps;
      _navigationStepIndex = steps.length > 1 ? 1 : 0;
      _routeProgressIndex = 0;
      await _drawAlternativeRouteLines();
      await _drawRouteLine(requestId: requestId);
      await _fitRoutePreview(points);
      if (!mounted || requestId != _routeRequestId || _selectedPoint == null) return;
      setState(() {
        _routeDistanceKm = (selectedRoute['distanceMeters'] as num).toDouble() / 1000;
        _routeDurationMinutes = (selectedRoute['durationSeconds'] as num).toDouble() / 60;
        _navigationInstruction = steps.length > 1 ? steps[1]['instruction'] as String : 'Продолжайте движение';
        _navigationRoadName = steps.length > 1 ? (steps[1]['name'] as String? ?? '') : '';
        _distanceToNextManeuver = 0;
        if (reroute) _isNavigating = true;
      });
    } catch (error) {
      if (mounted && requestId == _routeRequestId && _selectedPoint != null) {
        await _clearRouteLine();
        if (requestId != _routeRequestId || _selectedPoint == null) return;
        setState(() {
          _routePoints = [];
          _routeAlternatives = [];
          _selectedRouteIndex = 0;
          _navigationSteps = [];
          _routeDistanceKm = null;
          _routeDurationMinutes = null;
          _isNavigating = false;
        });
        _stopBirdMotionFusion();
      }
      if (mounted && requestId == _routeRequestId && !reroute) {
        if (error is PlatformException && error.code == 'GRAPH_NOT_READY') {
          setState(() => _isGraphReady = false);
          _showMessage('Нажмите «Загрузить граф (.bri)» внизу справа');
        } else {
          _showMessage('Не удалось построить маршрут: $error');
        }
      }
    } finally {
      if (mounted && requestId == _routeRequestId) {
        setState(() { _isBuildingRoute = false; _isRerouting = false; });
      }
    }
  }

  Future<void> _startNavigation() async {
    if (_routePoints.length < 2 || _selectedPoint == null) return;
    if (_currentPosition == null) await _initializeLocation();
    if (_currentPosition == null) {
      _showMessage('Для начала поездки включите GPS.');
      return;
    }
    _cameraFollowHoldTimer?.cancel();
    _cameraFollowPaused = false;
    _birdLastFixElapsedMs = 0;
    _birdGpsAnchor = _routePoints.first;
    _birdGpsAnchorElapsedMs = _birdNowMs();
    _birdGpsFixIntervalMs = 1000;
    _birdSpeedMetersPerSecond = 0;
    _birdHeading = _navigationBearing;
    _birdCorrectionLatitude = 0;
    _birdCorrectionLongitude = 0;
    _birdLastCameraUpdateMs = 0;
    _birdLastSourceUpdateMs = 0;
    await _ensureNavigationBirdLayer();
    await _setBirdViewportPadding(true);
    setState(() {
      _isNavigating = true;
      _navigationStepIndex = _navigationSteps.length > 1 ? 1 : 0;
    });
    try { await _routerChannel.invokeMethod('setNavigationScreenOn', true); } catch (_) {}
    await _startBirdMotionFusion();
    await _updateNavigationProgress(_currentPosition!);
    // Lock startup orientation to the first routed road segment. The initial
    // GPS match can select a nearby later segment while the vehicle is parked.
    final routeStart = _routePoints.first;
    final routeBearing = _bearingBetween(routeStart, _routePoints[1]);
    _navigationBearing = routeBearing;
    _birdBearingTo = routeBearing;
    _cameraBearing = routeBearing;
    _birdHeading = routeBearing;
    _lastMarkerPoint = routeStart;
    _acceptBirdGpsFix(_currentPosition!, routeStart);
    // Apply the route-up camera before the first navigation frame, rather than
    // waiting for the periodic camera-follow loop to rotate the map.
    final controller = _mapController;
    if (controller != null && _mapLoaded) {
      _cameraFollowInProgress = true;
      try {
        await controller.animateCamera(
          CameraUpdate.newCameraPosition(CameraPosition(
            target: routeStart, zoom: 17.8, bearing: routeBearing, tilt: 45,
          )),
          duration: const Duration(milliseconds: 180),
        );
      } finally {
        _cameraFollowInProgress = false;
      }
    }
    await _drawUserLocation();
  }

  Future<void> _finishNavigation() async {
    if (!mounted) return;
    setState(() {
      _isNavigating = false;
      _isRerouting = false;
      _navigationInstruction = '';
      _navigationStepIndex = 0;
    });
    _stopBirdFrameLoop();
    _stopBirdMotionFusion();
    _birdGpsAnchor = _lastMarkerPoint;
    final point = _lastMarkerPoint;
    final position = _currentPosition;
    if (point != null && position != null) {
      await _updateNavigationMarker(position, forcedPoint: point);
    }
    try { await _routerChannel.invokeMethod('setNavigationScreenOn', false); } catch (_) {}
  }

  Future<LatLng?> _updateNavigationProgress(Position position) async {
    if (!_isNavigating || _navigationSteps.isEmpty || _routePoints.isEmpty) return null;
    // Use the same projected point for progress and bird animation.
    // Raw GPS must never become the visible vehicle coordinate.
    final routeLockedPoint = _snapPositionToActiveRoute(position);
    _birdRouteSegmentIndex = _routeProgressIndex.clamp(0, _routePoints.length - 2).toInt();
    final nearestDistance = _lastRouteMatchDistanceMeters;
    while (_navigationStepIndex < _navigationSteps.length - 1) {
      final location = _navigationSteps[_navigationStepIndex]['location'] as List<dynamic>;
      final distance = Geolocator.distanceBetween(position.latitude, position.longitude,
        (location[1] as num).toDouble(), (location[0] as num).toDouble());
      if (distance > 28) break;
      _navigationStepIndex++;
    }
    final currentStep = _navigationSteps[_navigationStepIndex];
    final location = currentStep['location'] as List<dynamic>;
    final distance = Geolocator.distanceBetween(position.latitude, position.longitude,
      (location[1] as num).toDouble(), (location[0] as num).toDouble());
    var roadName = (currentStep['name'] as String? ?? '').trim();
    if (roadName.isEmpty && _navigationStepIndex + 1 < _navigationSteps.length) {
      roadName = (_navigationSteps[_navigationStepIndex + 1]['name'] as String? ?? '').trim();
    }
    if (mounted) setState(() {
      _navigationInstruction = currentStep['instruction'] as String? ?? 'Продолжайте движение';
      _navigationRoadName = roadName;
      _distanceToNextManeuver = distance;
    });
    if (nearestDistance > 65 && position.speed > 1.5) {
      final now = DateTime.now();
      final last = _lastRerouteAt;
      if (!_isBuildingRoute && (last == null || now.difference(last).inSeconds >= 20)) {
        _lastRerouteAt = now;
        await _buildRoute(reroute: true);
      }
    }
    return nearestDistance <= 40.0 ? routeLockedPoint : null;
  }

  void _pauseCameraFollowForPointer() {
    _cameraFollowHoldTimer?.cancel();
    if (!_cameraFollowPaused && mounted) {
      setState(() => _cameraFollowPaused = true);
    } else {
      _cameraFollowPaused = true;
    }
  }

  void _releaseCameraFollowPointer() {
    if (_activeMapPointers > 0) _activeMapPointers--;
    if (_activeMapPointers != 0) return;
    _cameraFollowHoldTimer?.cancel();
    _cameraFollowHoldTimer = Timer(const Duration(seconds: 9), () {
      if (mounted) setState(() => _cameraFollowPaused = false);
    });
  }

  Future<void> _followUserCamera(Position position) async {
    if (_isNavigating) return;
    final controller = _mapController;
    if (controller == null || !_mapLoaded || _cameraFollowPaused) return;
    final target = _lastMarkerPoint ?? LatLng(position.latitude, position.longitude);
    _cameraFollowInProgress = true;
    try {
      await controller.animateCamera(CameraUpdate.newCameraPosition(CameraPosition(
        target: target, zoom: _currentZoom, bearing: 0, tilt: 0,
      )), duration: const Duration(milliseconds: 300));
    } finally { _cameraFollowInProgress = false; }
  }

  Future<void> _closeSelectedPoint() async {
    _routeRequestId++;
    _stopBirdFrameLoop();
    await _setBirdViewportPadding(false);
    final controller = _mapController;
    if (controller != null && _mapLoaded) {
      try {
        final ids = await controller.getSourceIds();
        if (ids.contains('bake-navigation-bird-source')) {
          await controller.setGeoJsonSource('bake-navigation-bird-source', {
            'type': 'FeatureCollection', 'features': <Map<String, dynamic>>[],
          });
        }
      } catch (_) {}
    }
    _stopBirdMotionFusion();
    await _clearRouteLine();
    if (mounted) {
      setState(() {
        _selectedPoint = null;
        _selectedAddress = '';
        _routeDistanceKm = null;
        _routeDurationMinutes = null;
        _routePoints = [];
        _routeAlternatives = [];
        _selectedRouteIndex = 0;
        _navigationSteps = [];
        _isNavigating = false;
        _navigationInstruction = '';
        _navigationRoadName = '';
        _navigationStepIndex = 0;
        _routeProgressIndex = 0;
        _isResolvingPoint = false;
        _isBuildingRoute = false;
        _isRerouting = false;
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
    _addressSearchDebounce?.cancel();
    FocusManager.instance.primaryFocus?.unfocus();
    SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
    setState(() {
      _searchController.text = _addressLabel(feature);
      _addressResults = [];
    });
    await _showSelectedPoint(LatLng(latitude, longitude), address: _addressLabel(feature));
  }

  void _onMapCreated(MapLibreMapController controller) {
    _mapController = controller;
  }

  Future<void> _restoreNavigationBirdLayer() async {
    final controller = _mapController;
    if (controller == null || !_mapLoaded || !_isNavigating) return;
    try {
      await _ensureNavigationBirdLayer();
      final point = _birdPositionAt(_birdNowMs()) ?? _lastMarkerPoint;
      if (point == null) return;
      await controller.setGeoJsonSource('bake-navigation-bird-source', {
        'type': 'Feature', 'properties': {'bearing': _birdBearingTo},
        'geometry': {'type': 'Point', 'coordinates': [point.longitude, point.latitude]},
      });
      _lastMarkerPoint = point;
      await _setBirdViewportPadding(true);
      if (!_cameraFollowPaused) await _followBirdCamera(point, _birdBearingTo, _birdSpeedMetersPerSecond);
      _startBirdFrameLoop();
    } catch (error) {
      debugPrint('BAKE MAPS navigation bird restore failed: $error');
      _birdStyleReady = false;
    }
  }

  Future<void> _onStyleLoaded() async {
    _birdStyleReady = false;
    _birdViewportPaddingApplied = false;
    await _registerMapObjectImages();
    if (mounted) {
      setState(() => _mapLoaded = true);
      await _ensureNavigationBirdLayer();
      final position = _currentPosition;
      if (position != null && !_hasCenteredOnLocation && !_isNavigating && _routePoints.length < 2) {
        _hasCenteredOnLocation = true;
        await _mapController?.animateCamera(CameraUpdate.newCameraPosition(
          CameraPosition(target: LatLng(position.latitude, position.longitude), zoom: 15),
        ));
      }
      if (_routePoints.length > 1) await _drawRouteLine();
      if (_isNavigating) {
        await _restoreNavigationBirdLayer();
      } else {
        if (_routePoints.length > 1) {
          await _setBirdViewportPadding(true);
          if (_lastMarkerPoint != null && !_cameraFollowPaused) {
            _cameraFollowInProgress = true;
            try {
              await _mapController?.animateCamera(CameraUpdate.newCameraPosition(CameraPosition(
                target: _lastMarkerPoint!, zoom: 17.0, bearing: _navigationBearing, tilt: 0,
              )));
            } finally { _cameraFollowInProgress = false; }
          }
        }
        await _drawUserLocation();
      }
      unawaited(_initializeOfflineGeocoderStatus());
    }
  }

  Future<void> _registerMapObjectIcon(String name,String glyph,{bool roadSign=false,bool trafficLight=false,bool pedestrianCrossing=false}) async {
    final controller=_mapController;if(controller==null)return;const size=40.0;final recorder=ui.PictureRecorder();final canvas=ui.Canvas(recorder);final bounds=ui.Rect.fromLTWH(2,2,36,36);
    final fill=ui.Paint()..color=roadSign?const ui.Color(0xFFFFFFFF):const ui.Color(0xFF263238);
    if(roadSign){canvas.drawCircle(const ui.Offset(20,20),17,fill);canvas.drawCircle(const ui.Offset(20,20),17,ui.Paint()..color=const ui.Color(0xFFD32F2F)..style=ui.PaintingStyle.stroke..strokeWidth=4);}else{canvas.drawRRect(ui.RRect.fromRectAndRadius(bounds,const ui.Radius.circular(9)),fill);canvas.drawRRect(ui.RRect.fromRectAndRadius(bounds,const ui.Radius.circular(9)),ui.Paint()..color=const ui.Color(0xFFFFFFFF)..style=ui.PaintingStyle.stroke..strokeWidth=2);}
    if(trafficLight){final colors=[const ui.Color(0xFFE53935),const ui.Color(0xFFFFC107),const ui.Color(0xFF43A047)];for(var i=0;i<3;i++){canvas.drawCircle(ui.Offset(20,10+i*10),4.2,ui.Paint()..color=colors[i]);}}else if(pedestrianCrossing){final stripe=ui.Paint()..color=const ui.Color(0xFFFFFFFF);for(var i=0;i<5;i++){canvas.drawRRect(ui.RRect.fromRectAndRadius(ui.Rect.fromLTWH(5+i*6,7,3.5,26),const ui.Radius.circular(1)),stripe);}}else{final p=TextPainter(text:TextSpan(text:glyph,style:TextStyle(color:roadSign?const ui.Color(0xFF212121):const ui.Color(0xFFFFFFFF),fontSize:glyph.length>2?10:16,fontWeight:FontWeight.w900)),textDirection:TextDirection.ltr,textAlign:TextAlign.center)..layout(maxWidth:34);p.paint(canvas,ui.Offset((size-p.width)/2,(size-p.height)/2));}
    final picture=recorder.endRecording();final image=await picture.toImage(40,40);final data=await image.toByteData(format:ui.ImageByteFormat.png);picture.dispose();image.dispose();if(data!=null)await controller.addImage(name,data.buffer.asUint8List());
  }
  Future<void> _registerMapObjectImages() async {
    await _registerNavigationArrow();
    await _registerBusStopImage();await _registerMapObjectIcon('bake_camera','📷');await _registerMapObjectIcon('bake_traffic_light','',trafficLight:true);await _registerMapObjectIcon('bake_pedestrian_crossing','',pedestrianCrossing:true);await _registerMapObjectIcon('bake_speed_bump','≋');
    await _registerMapObjectIcon('bake_sign_stop','STOP',roadSign:true);
    await _registerMapObjectIcon('bake_sign_yield','▼',roadSign:true);
    await _registerMapObjectIcon('bake_sign_no_entry','−',roadSign:true);
    await _registerMapObjectIcon('bake_sign_speed_20','20',roadSign:true);
    await _registerMapObjectIcon('bake_sign_speed_40','40',roadSign:true);
    await _registerMapObjectIcon('bake_sign_speed_60','60',roadSign:true);
    await _registerMapObjectIcon('bake_sign_speed_80','80',roadSign:true);
    await _registerMapObjectIcon('bake_sign_pedestrian','🚸',roadSign:true);
    await _registerMapObjectIcon('bake_sign_no_parking','P̸',roadSign:true);
    await _registerMapObjectIcon('bake_sign_warning','!',roadSign:true);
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
    // Prefer the archive imported by ADMIN. The old local archive remains a fallback.
    try {
      final sharedUrl = await _sharedChannel.invokeMethod<String>('loadPmtilesFromFolder');
      if (sharedUrl != null && sharedUrl.isNotEmpty) {
        await _applyLocalMap(sharedUrl);
        return;
      }
    } catch (_) {
      // Fall back to the previously imported local archive.
    }
    try {
      final directory = await getApplicationDocumentsDirectory();
      final mapFile = File('${directory.path}/BAKE_MAPS/$_mapFileName');
      if (await mapFile.exists() && await mapFile.length() > 0) {
        final localUrl = await _sharedChannel.invokeMethod<String>(
          'startPmtilesFileServer',
          {'path': mapFile.path},
        );
        if (localUrl == null || localUrl.isEmpty) {
          throw const FileSystemException('Не удалось запустить локальный сервер PMTiles.');
        }
        await _applyLocalMap(localUrl);
      }
    } catch (_) {
      // Keep the development map available if neither archive can be read.
    }
  }

  Future<void> _loadGeocoderGeoJson() async {
    if (_geocoderGeoJsonLoaded) return;
    try {
      final raw = await rootBundle.loadString('data/import/osm-neighborhood-labels.geojson');
      final data = jsonDecode(raw) as Map<String, dynamic>;
      _bundledGeocoderFeatures = (data['features'] as List<dynamic>? ?? [])
          .whereType<Map<String, dynamic>>()
          .map((feature) {
            final properties = Map<String, dynamic>.from(feature['properties'] as Map? ?? {});
            properties['source'] = 'OSM GeoJSON';
            return <String, dynamic>{...feature, 'properties': properties};
          }).toList();
    } catch (_) {
      _bundledGeocoderFeatures = [];
    } finally {
      _geocoderGeoJsonLoaded = true;
    }
  }

  Future<void> _loadSharedEdits() async {
    try {
      _hasSharedEditsFolder = await _sharedChannel.invokeMethod<bool>('hasSharedFolder') ?? false;
      if (!_hasSharedEditsFolder) return;
      final raw = await _sharedChannel.invokeMethod<String>('readSharedEdits');
      if (raw == null || raw.isEmpty) {
        _sharedFeatures = [];
      } else {
        final data = jsonDecode(raw) as Map<String, dynamic>;
        _sharedFeatures = (data['features'] as List<dynamic>? ?? [])
            .whereType<Map<String, dynamic>>()
            .toList();
      }
    } catch (_) {
      _hasSharedEditsFolder = false;
    }
  }

  Future<void> _applyLocalMap(String pmtilesUrl) async {
    final styleText = await rootBundle.loadString(
      'assets/styles/bake-maps.json',
    );
    final style = jsonDecode(styleText) as Map<String, dynamic>;
    final styleLayers = style['layers'] as List<dynamic>;
    await _loadSharedEdits();
    final sources = style['sources'] as Map<String, dynamic>;
    final source = sources['bake-kazakhstan'] as Map<String, dynamic>;
    source['url'] = pmtilesUrl;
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
    sources['bake-admin-edits'] = {'type':'geojson','data':{'type':'FeatureCollection','features':_featuresForMap(_sharedFeatures)}};
    styleLayers.addAll([
      {'id':'bake-admin-fill','type':'fill','source':'bake-admin-edits','filter':['==',['geometry-type'],'Polygon'],'paint':{'fill-color':'#e9b83f','fill-opacity':0.28}},
       {'id':'bake-admin-camera-coverage','type':'fill','source':'bake-admin-edits','filter':['==',['get','kind'],'camera_coverage'],'paint':{'fill-color':'#7B1FA2','fill-opacity':0.18,'fill-outline-color':'#7B1FA2'}},
       {'id':'bake-admin-crossing-zebra','type':'fill','source':'bake-admin-edits','filter':['==',['get','kind'],'crossing_zebra'],'paint':{'fill-color':'#FFFFFF','fill-opacity':0.98,'fill-outline-color':'#555555'}},
      {'id':'bake-admin-line','type':'line','source':'bake-admin-edits','filter':['all',['==',['geometry-type'],'LineString'],['!=',['get','kind'],'crossing'],['!=',['get','kind'],'street']],'paint':{'line-color':'#2878B8','line-width':['interpolate',['linear'],['zoom'],10,1.3,13,2.4,16,3.4,19,4.8,22,7]}},
      {'id':'bake-admin-point-marker','type':'circle','source':'bake-admin-edits','filter':['all',['==',['geometry-type'],'Point'],['!=',['get','kind'],'street'],['!=',['get','kind'],'bus_stop'],['!=',['get','kind'],'house_number'],['!=',['get','kind'],'camera'],['!=',['get','kind'],'traffic_light'],['!=',['get','kind'],'road_sign'],['!=',['get','kind'],'speed_bump']],'paint':{'circle-radius':['interpolate',['linear'],['zoom'],10,3,14,5,18,7],'circle-color':['match',['get','kind'],'school','#2E7D32','hospital','#C62828','shop','#EF6C00','crossing','#00838F','parking','#455A64','#F2C94C'],'circle-stroke-color':'#FFFFFF','circle-stroke-width':1.5}},
      {'id':'bake-admin-camera-icon','type':'symbol','source':'bake-admin-edits','minzoom':11,'filter':['all',['==',['geometry-type'],'Point'],['==',['get','kind'],'camera']],'layout':{'icon-image':'bake_camera','icon-size':['interpolate',['linear'],['zoom'],11,0.4,15,0.7,19,0.9],'icon-anchor':'bottom','icon-allow-overlap':false,'icon-ignore-placement':false}},
{'id':'bake-admin-traffic-light-icon','type':'symbol','source':'bake-admin-edits','minzoom':11,'filter':['all',['==',['geometry-type'],'Point'],['==',['get','kind'],'traffic_light']],'layout':{'icon-image':'bake_traffic_light','icon-size':['interpolate',['linear'],['zoom'],11,0.4,15,0.7,19,0.9],'icon-anchor':'bottom','icon-allow-overlap':false,'icon-ignore-placement':false}},
{'id':'bake-admin-speed-bump-icon','type':'symbol','source':'bake-admin-edits','minzoom':12,'filter':['all',['==',['geometry-type'],'Point'],['==',['get','kind'],'speed_bump']],'layout':{'icon-image':'bake_speed_bump','icon-size':['interpolate',['linear'],['zoom'],12,0.4,15,0.7,19,0.9],'icon-anchor':'bottom','icon-allow-overlap':false,'icon-ignore-placement':false}},
{'id':'bake-admin-road-sign-icon','type':'symbol','source':'bake-admin-edits','minzoom':11,'filter':['all',['==',['geometry-type'],'Point'],['==',['get','kind'],'road_sign']],'layout':{'icon-image':['match',['get','sign_code'],'stop','bake_sign_stop','yield','bake_sign_yield','no_entry','bake_sign_no_entry','speed_20','bake_sign_speed_20','speed_40','bake_sign_speed_40','speed_60','bake_sign_speed_60','speed_80','bake_sign_speed_80','pedestrian','bake_sign_pedestrian','no_parking','bake_sign_no_parking','warning','bake_sign_warning','bake_sign_warning'],'icon-size':['interpolate',['linear'],['zoom'],11,0.4,15,0.7,19,0.9],'icon-anchor':'bottom','icon-allow-overlap':false,'icon-ignore-placement':false}},
      {'id':'bake-admin-bus-stop-icon','type':'symbol','source':'bake-admin-edits','minzoom':12,'filter':['all',['==',['geometry-type'],'Point'],['==',['get','kind'],'bus_stop']],'layout':{'icon-image':'bake_bus_stop','icon-size':['interpolate',['linear'],['zoom'],12,1.44,16,1.8,19,2.16],'icon-anchor':'center','icon-allow-overlap':true,'icon-ignore-placement':false}},
      {'id':'bake-admin-bus-stop-label','type':'symbol','source':'bake-admin-edits','minzoom':13,'filter':['all',['==',['geometry-type'],'Point'],['==',['get','kind'],'bus_stop']],'layout':{'text-field':['coalesce',['get','name:ru'],['get','name:kk'],['get','name'],''],'text-font':['Open Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],14.5,10.5,17,14],'text-offset':[0,0.15],'text-anchor':'top','text-max-width':11,'text-allow-overlap':true,'text-ignore-placement':true,'text-optional':true},'paint':{'text-color':'#202020','text-halo-color':'#FFFFFF','text-halo-width':1.6}},
      {'id':'bake-admin-house-number-label','type':'symbol','source':'bake-admin-edits','minzoom':16,'filter':['all',['==',['geometry-type'],'Point'],['==',['get','kind'],'house_number']],'layout':{'text-field':['coalesce',['get','number'],''],'text-font':['Open Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],16,10,18,12,19,13],'text-offset':[0,0.45],'text-anchor':'top','text-max-width':5,'text-allow-overlap':false,'text-ignore-placement':false},'paint':{'text-color':'#202020','text-halo-color':'#FFFFFF','text-halo-width':1.6}},
      {'id':'bake-admin-school-label','type':'symbol','source':'bake-admin-edits','minzoom':13.5,'filter':['all',['==',['geometry-type'],'Point'],['==',['get','kind'],'school']],'layout':{'text-field':['coalesce',['get','name'],''],'text-font':['Open Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],14.5,11,17,14],'text-offset':[0,0.15],'text-anchor':'top','text-max-width':10,'text-allow-overlap':true,'text-ignore-placement':true,'text-optional':true},'paint':{'text-color':'#202020','text-halo-color':'#FFFFFF','text-halo-width':1.6}},
       {'id':'bake-admin-shop-label','type':'symbol','source':'bake-admin-edits','minzoom':10,'filter':['all',['==',['geometry-type'],'Point'],['==',['get','kind'],'shop']],'layout':{'text-field':['coalesce',['get','name'],['get','kind_label'],''],'text-font':['Open Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],10,7,13,9,16,11,19,13],'text-offset':[0,0.15],'text-anchor':'top','text-max-width':10,'text-allow-overlap':true,'text-ignore-placement':true,'text-optional':true},'paint':{'text-color':'#202020','text-halo-color':'#FFFFFF','text-halo-width':1.6}},
      {'id':'bake-admin-point-label','type':'symbol','source':'bake-admin-edits','minzoom':10,'filter':['all',['==',['geometry-type'],'Point'],['!=',['get','kind'],'bus_stop'],['!=',['get','kind'],'house_number'],['!=',['get','kind'],'school'],['!=',['get','kind'],'shop'],['!=',['get','kind'],'camera'],['!=',['get','kind'],'traffic_light'],['!=',['get','kind'],'road_sign'],['!=',['get','kind'],'speed_bump']],'layout':{'text-field':['coalesce',['get','name'],['get','kind_label'],''],'text-font':['Open Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],10,7,13,9,16,11,19,13],'text-offset':[0,1.3],'text-anchor':'top','text-allow-overlap':false},'paint':{'text-color':'#202020','text-halo-color':'#FFFFFF','text-halo-width':1.6}},
      {'id':'bake-admin-line-label','type':'symbol','source':'bake-admin-edits','minzoom':13,'filter':['all',['==',['geometry-type'],'LineString'],['==',['get','kind'],'street']],'layout':{'symbol-placement':'line','text-field':['coalesce',['get','name'],['get','kind_label'],''],'text-font':['Open Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],11,7.5,15,10,17,12.5,19,15,22,18],'text-max-width':10,'text-allow-overlap':false,'text-ignore-placement':false},'paint':{'text-color':'#202020','text-halo-color':'#FFFFFF','text-halo-width':1.6}},
      {'id':'bake-admin-other-line-label','type':'symbol','source':'bake-admin-edits','filter':['all',['==',['geometry-type'],'LineString'],['!=',['get','kind'],'street']],'layout':{'symbol-placement':'line','text-field':['coalesce',['get','name'],['get','kind_label'],''],'text-size':['interpolate',['linear'],['zoom'],10,7,14,9,18,12,20,13],'text-font':['Open Sans Regular'],'text-allow-overlap':false},'paint':{'text-color':'#202020','text-halo-color':'#FFFFFF','text-halo-width':1.6}},
      {'id':'bake-admin-area-label','type':'symbol','source':'bake-admin-edits','minzoom':11,'filter':['all',['==',['geometry-type'],'Polygon'],['==',['get','kind'],'district']],'layout':{'text-field':['coalesce',['get','name'],['get','kind_label'],''],'text-font':['Open Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],11,8,14,10,17,12,20,14],'text-max-width':12,'text-allow-overlap':false,'text-ignore-placement':false,'text-optional':true},'paint':{'text-color':'#202020','text-halo-color':'#FFFFFF','text-halo-width':1.6}},
      {'id':'bake-admin-other-area-label','type':'symbol','source':'bake-admin-edits','filter':['all',['==',['geometry-type'],'Polygon'],['!=',['get','kind'],'district']],'layout':{'text-field':['coalesce',['get','name'],['get','kind_label'],''],'text-size':['interpolate',['linear'],['zoom'],9,7,13,9,17,12,20,13],'text-font':['Open Sans Regular'],'text-allow-overlap':false},'paint':{'text-color':'#202020','text-halo-color':'#FFFFFF','text-halo-width':1.6}}
    ]);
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
        'text-allow-overlap': false,
        'text-ignore-placement': false,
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

  Future<void> _initializeOfflineGeocoderStatus() async {
    String? connectionError;
    try {
      await BakeOfflineGeocoder.instance.initialize();
    } catch (error) {
      connectionError = error.toString();
    }
    final ready = BakeOfflineGeocoder.instance.isReady;
    if (!mounted) return;
    final wasReady = _isOfflineGeocoderReady;
    setState(() => _isOfflineGeocoderReady = ready);
    if (ready && !wasReady) {
      _showMessage('Геокодер подключён');
    } else if (connectionError != null) {
      _showMessage('Ошибка подключения геокодера: ' + connectionError);
    }
  }

  Future<void> _importAddressDatabase() async {
    if (_isImportingAddressDb) return;
    final selected = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['db', 'sqlite', 'gz', 'zip'],
    );
    if (selected.isEmpty) return;
    final path = selected.first.path;
    if (path == null) {
      _showMessage('Не удалось открыть выбранную базу.');
      return;
    }
    setState(() => _isImportingAddressDb = true);
    try {
      final count = await BakeOfflineGeocoder.instance.installDatabaseFromFile(File(path));
      if (mounted) {
        setState(() => _isOfflineGeocoderReady = BakeOfflineGeocoder.instance.isReady);
        _showMessage('Геокодер подключён: ' + count.toString() + ' объектов.');
      }
    } catch (error) {
      if (mounted) _showMessage('Не удалось подключить базу адресов: ' + error.toString());
    } finally {
      if (mounted) setState(() => _isImportingAddressDb = false);
    }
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
      if (await temporaryFile.length() != await source.length()) {
        throw const FileSystemException('Копирование PMTiles завершилось не полностью.');
      }
      final check = await temporaryFile.open();
      final copiedMagic = await check.read(7);
      await check.close();
      if (ascii.decode(copiedMagic, allowInvalid: true) != 'PMTiles') {
        throw const FormatException('Скопированный файл PMTiles повреждён.');
      }
      File? backup;
      if (await destination.exists()) {
        backup = File('${destination.path}.previous');
        if (await backup.exists()) await backup.delete();
        await destination.rename(backup.path);
      }
      File importedFile;
      try {
        importedFile = await temporaryFile.rename(destination.path);
      } catch (_) {
        if (backup != null && await backup.exists()) {
          await backup.rename(destination.path);
        }
        rethrow;
      }
      final localUrl = await _sharedChannel.invokeMethod<String>(
        'startPmtilesFileServer',
        {'path': importedFile.path},
      );
      if (localUrl == null || localUrl.isEmpty) {
        if (backup != null && await backup.exists()) {
          await importedFile.delete();
          await backup.rename(destination.path);
        }
        throw const FileSystemException('Не удалось запустить локальный сервер PMTiles.');
      }
      if (backup != null && await backup.exists()) await backup.delete();
      await _applyLocalMap(localUrl);
      _showMessage('Офлайн-карта Казахстана подключена.');
    } catch (error) {
      _showMessage('Не удалось подключить карту: $error');
    } finally {
      if (mounted) setState(() => _isImporting = false);
    }
  }

  void _toggleTheme() { if (!_hasLocalMap || _dayStyleString == null) { _showMessage('Сначала подключите карту BAKE MAPS.'); return; } if (_isNight) { setState(() { _isNight=false; _styleString=_dayStyleString!; _mapLoaded=false; }); return; } final style=jsonDecode(_styleString) as Map<String,dynamic>; for (final item in style['layers'] as List<dynamic>) { final layer=item as Map<String,dynamic>; final p=layer['paint']; if (p is! Map<String,dynamic>) continue; final id=layer['id']; if (id=='background') p['background-color']='#171B20'; if (id=='landcover'||id=='landuse') p['fill-color']='#293036'; if (id=='water') p['fill-color']='#172E3A'; if (id=='building') p['fill-color']='#343A40'; if (id=='roads-casing') p['line-color']='#343A40'; if (id=='roads') p['line-color']=['match',['get','class'],'motorway','#D69A45','trunk','#D19A50','primary','#C98D43','secondary','#B98142','tertiary','#A87943','minor','#8D765A','service','#77736B','#77736B']; if (id=='water-labels'||id=='road-labels'||id=='place-labels'||id=='house-numbers') { p['text-color']='#F4F1E8'; p['text-halo-color']='#252B30'; } } setState(() { _isNight=true; _styleString=jsonEncode(style); _mapLoaded=false; }); }

  void _clearAddressSearch() {
    _addressSearchDebounce?.cancel();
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

  void _openToolsScreen() {
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (screenContext) => Scaffold(
        appBar: AppBar(title: const Text('Инструменты карты')),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Card(child: ListTile(
              leading: const Icon(Icons.route, color: Color(0xFFF2C94C)),
              title: const Text('Граф дорог'),
              subtitle: Text(_isGraphReady ? 'Граф загружен' : 'Граф ещё не загружен'),
              trailing: _isImportingGraph ? const CircularProgressIndicator() : const Icon(Icons.chevron_right),
              onTap: _isImportingGraph ? null : () async {
                Navigator.of(screenContext).pop();
                await _importGraph();
              },
            )),
            Card(child: ListTile(
              leading: const Icon(Icons.storage, color: Color(0xFFF2C94C)),
              title: const Text('База адресов Bake Geocoder'),
              subtitle: Text(_isImportingAddressDb ? 'Подключение базы…' : _isOfflineGeocoderReady ? 'Геокодер подключён' : 'Геокодер не подключён'),
              trailing: _isImportingAddressDb ? const CircularProgressIndicator() : const Icon(Icons.chevron_right),
              onTap: _isImportingAddressDb ? null : () async {
                Navigator.of(screenContext).pop();
                await _importAddressDatabase();
              },
            )),
            Card(child: ListTile(
              leading: const Icon(Icons.map, color: Color(0xFFF2C94C)),
              title: const Text('Карта Казахстана'),
              subtitle: Text(_hasLocalMap ? 'Карта подключена' : 'Подключить файл карты'),
              trailing: _isImporting ? const CircularProgressIndicator() : const Icon(Icons.chevron_right),
              onTap: _isImporting ? null : () async {
                Navigator.of(screenContext).pop();
                await _importMap();
              },
            )),
            Card(child: ListTile(
              leading: Icon(_isNight ? Icons.light_mode : Icons.dark_mode, color: const Color(0xFFF2C94C)),
              title: Text(_isNight ? 'Дневная тема' : 'Ночная тема'),
              onTap: () { Navigator.of(screenContext).pop(); _toggleTheme(); },
            )),
            Card(child: ListTile(
              leading: const Icon(Icons.public, color: Color(0xFFF2C94C)),
              title: const Text('Показать всю карту'),
              onTap: () { Navigator.of(screenContext).pop(); _resetView(); },
            )),
          ],
        ),
      ),
    ));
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
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_reloadSharedMapAfterResume());
      if (_isNavigating) unawaited(_resumeNavigationAfterAppSwitch());
    }
  }

  Future<void> _resumeNavigationAfterAppSwitch() async {
    // Keep the active route and step index; refresh the GPS fix/stream rather
    // than rebuilding or clearing navigation when returning from another app.
    await _initializeLocation();
    if (!mounted || !_isNavigating) return;
    await _restoreNavigationBirdLayer();
  }

  Future<void> _reloadSharedMapAfterResume() async {
    await _loadSharedEdits();
    if (!_hasLocalMap || !_mapLoaded) return;
    final controller = _mapController;
    if (controller == null) return;
    try {
      await controller.setGeoJsonSource(
        'bake-admin-edits',
        {
          'type': 'FeatureCollection',
          'features': _featuresForMap(_sharedFeatures),
        },
      );
    } catch (_) {
      // Keep the current map visible if the source is temporarily unavailable.
    }
  }

  @override
  void dispose() {
    _cameraFollowHoldTimer?.cancel();
    _stopBirdFrameLoop();
    _stopBirdMotionFusion();
    WidgetsBinding.instance.removeObserver(this);
    _positionSubscription?.cancel();
    _addressSearchDebounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadLocalMapIfPresent();
    unawaited(_loadGeocoderGeoJson());
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // Initialize the offline graph before the first GPS fix is processed.
      await _initializeRouter();
      if (mounted) await _initializeLocation();
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(
        children: [
          Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (_) {
              _activeMapPointers++;
              _pauseCameraFollowForPointer();
            },
            onPointerUp: (_) => _releaseCameraFollowPointer(),
            onPointerCancel: (_) => _releaseCameraFollowPointer(),
            child: MapLibreMap(
            key: ValueKey(_styleString),
            styleString: _styleString,
            initialCameraPosition: const CameraPosition(
              target: LatLng(48.0196, 66.9237),
              zoom: 15.0,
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
            onCameraMove: (position) {
              _currentZoom = position.zoom;
              if (_isPickingDestination) _pendingDestinationPoint = position.target;
            },
            onMapClick: (point, coordinates) => _handleMapTap(coordinates),
            ),
          ),
          if (_isNavigating || _selectedPoint == null)
          Positioned(
            left: 16,
            right: 76,
            top: 12,
            child: SafeArea(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                decoration: BoxDecoration(
                  color: const Color(0xF211151B),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: const Color(0x6650D890)),
                  boxShadow: const [BoxShadow(color: Colors.black38, blurRadius: 12, offset: Offset(0, 4))],
                ),
                child: Row(children: [
                  Icon(
                    _navigationInstruction.toLowerCase().contains('налево') ? Icons.turn_left :
                    _navigationInstruction.toLowerCase().contains('направо') ? Icons.turn_right :
                    _navigationInstruction.toLowerCase().contains('развер') ? Icons.u_turn_left : Icons.straight,
                    color: const Color(0xFF35D879), size: 26,
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _isNavigating ? _navigationInstruction : _routePoints.length > 1 ? 'Маршрут построен' : 'BAKE MAPS',
                        maxLines: 2, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w800),
                      ),
                      if (_isNavigating) ...[
                        if (_navigationRoadName.isNotEmpty)
                          Text(_navigationRoadName,
                            maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Color(0xFFF2C94C), fontSize: 13, fontWeight: FontWeight.w800)),
                        Text('Через ${_formatDistance(_distanceToNextManeuver)}',
                          style: const TextStyle(color: Color(0xFF35D879), fontSize: 14, fontWeight: FontWeight.w700)),
                        Text('Осталось: ${_formatDistance(_remainingRouteMeters())}',
                          style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w600)),
                      ],
                      if (_isRerouting)
                        const Text('Перестраиваем маршрут…', style: TextStyle(color: Color(0xFFF2C94C), fontSize: 12)),
                    ],
                  )),

                ]),
              ),
            ),
          ),
          if (!_isNavigating)
            Positioned(
              left: 16,
              right: 16,
              top: 88,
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
                      onChanged: (value) {
                        setState(() {});
                        _scheduleAddressAutocomplete(value);
                      },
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

          if (_isPickingDestination)
            Positioned.fill(
              child: IgnorePointer(
                child: Center(
                  child: Padding(
                    // Keep the tip of the single pin exactly on the map center.
                    padding: const EdgeInsets.only(bottom: 26),
                    child: Icon(
                      Icons.location_on,
                      color: const Color(0xFFF2C94C),
                      size: 52,
                      shadows: const [Shadow(color: Colors.black54, blurRadius: 8)],
                    ),
                  ),
                ),
              ),
            ),
          if (_isPickingDestination)
            Positioned(
              left: 16, right: 16, bottom: 16,
              child: SafeArea(
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xF211151B),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: const Color(0x99F2C94C)),
                  ),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const Text('Передвиньте карту под меткой и подтвердите точку B',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 8),
                    Row(children: [
                      Expanded(child: OutlinedButton(
                        onPressed: _cancelDestinationPicking,
                        child: const Text('Отмена'),
                      )),
                      const SizedBox(width: 10),
                      Expanded(child: FilledButton.icon(
                        onPressed: _confirmDestinationPicking,
                        icon: const Icon(Icons.check),
                        label: const Text('Подтвердить'),
                        style: FilledButton.styleFrom(backgroundColor: const Color(0xFFF2C94C), foregroundColor: const Color(0xFF11151B)),
                      )),
                    ]),
                  ]),
                ),
              ),
            ),

          if (_selectedPoint != null && !_isPickingDestination)
            Positioned(
              left: 12,
              right: 12,
              bottom: 10,
              child: SafeArea(
                child: Container(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                  decoration: BoxDecoration(
                    color: const Color(0xF211151B),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: const Color(0x99F2C94C)),
                    boxShadow: const [BoxShadow(color: Colors.black45, blurRadius: 16, offset: Offset(0, 4))],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(children: [
                        const Icon(Icons.location_on, color: Color(0xFFF2C94C), size: 20),
                        const SizedBox(width: 7),
                        Expanded(child: Text(_selectedAddress, maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 13))),
                        Text(_isResolvingPoint ? '…' : _routeSummary(),
                          style: const TextStyle(color: Color(0xFFF2C94C), fontSize: 12, fontWeight: FontWeight.w800)),
                        IconButton(
                          constraints: const BoxConstraints.tightFor(width: 32, height: 32),
                          padding: EdgeInsets.zero,
                          onPressed: _closeSelectedPoint,
                          icon: const Icon(Icons.close, color: Colors.white70, size: 19),
                        ),
                      ]),
                      if (!_isNavigating && _routeAlternatives.length > 1) ...[
                        const SizedBox(height: 3),
                        SizedBox(
                          height: 42,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            padding: EdgeInsets.zero,
                            itemCount: _routeAlternatives.length,
                            separatorBuilder: (_, _) => const SizedBox(width: 7),
                            itemBuilder: (context, index) {
                              final option = _routeAlternatives[index];
                              final km = ((option['distanceMeters'] as num).toDouble() / 1000).toStringAsFixed(1);
                              final minutes = ((option['durationSeconds'] as num).toDouble() / 60).round();
                              final selected = index == _selectedRouteIndex;
                              return ChoiceChip(
                                selected: selected,
                                label: Text('${index + 1} · $km км · $minutes мин'),
                                onSelected: _isBuildingRoute ? null : (_) => _selectRouteAlternative(index),
                                selectedColor: const Color(0xFF28C76F),
                                backgroundColor: const Color(0xFF303844),
                                labelStyle: TextStyle(
                                  color: selected ? const Color(0xFF11151B) : Colors.white,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w800,
                                ),
                                visualDensity: VisualDensity.compact,
                                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                side: BorderSide(color: selected ? const Color(0xFF28C76F) : Colors.white24),
                              );
                            },
                          ),
                        ),
                      ],
                      if (_isNavigating && _isRerouting)
                        const Align(
                          alignment: Alignment.centerLeft,
                          child: Text('Перестраиваем маршрут…',
                            style: TextStyle(color: Color(0xFFF2C94C), fontSize: 11)),
                        ),
                      const SizedBox(height: 5),
                      Row(children: [
                        if (!_isNavigating) ...[
                          Expanded(
                            flex: 4,
                            child: OutlinedButton.icon(
                              onPressed: _isBuildingRoute ? null : _startDestinationPicking,
                              icon: const Icon(Icons.open_with, size: 17),
                              label: const Text('Точка B', maxLines: 1),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: const Color(0xFFF2C94C),
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
                                side: const BorderSide(color: Colors.white54),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                        ],
                        Expanded(
                          flex: 6,
                          child: FilledButton.icon(
                            onPressed: _isBuildingRoute
                                ? null
                                : _isNavigating
                                    ? _finishNavigation
                                    : _routePoints.length > 1
                                        ? _startNavigation
                                        : _buildRoute,
                            style: FilledButton.styleFrom(
                              backgroundColor: _isNavigating ? const Color(0xFFCE3B3B) : const Color(0xFFF2C94C),
                              foregroundColor: _isNavigating ? Colors.white : const Color(0xFF11151B),
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
                            ),
                            icon: _isBuildingRoute
                                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                                : Icon(_isNavigating ? Icons.stop : _routePoints.length > 1 ? Icons.play_arrow : Icons.directions, size: 18),
                            label: Text(
                              _isBuildingRoute
                                  ? (_isRerouting ? 'Перестраиваем…' : 'Строим…')
                                  : _isNavigating
                                      ? 'Завершить'
                                      : _routePoints.length > 1
                                          ? 'Начать поездку'
                                          : 'Построить маршрут',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
                            ),
                          ),
                        ),
                      ]),
                    ],
                  ),
                ),
              ),
            ),
          Positioned(
            top: 76,
            right: 10,
            child: SafeArea(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      shape: BoxShape.circle,
                      border: Border.all(color: const Color(0xFFD32F2F), width: 4),
                      boxShadow: const [BoxShadow(color: Colors.black45, blurRadius: 5)],
                    ),
                    child: Text(
                      _displaySpeedLimitKmh?.toString() ?? '—',
                      style: const TextStyle(color: Colors.black, fontSize: 18, fontWeight: FontWeight.w900),
                    ),
                  ),
                  const SizedBox(height: 2),
                  const Text('км/ч', style: TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 5),
                  Container(
                    width: 48,
                    height: 48,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: const Color(0xFF1769D2),
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.white, width: 2),
                      boxShadow: const [BoxShadow(color: Colors.black45, blurRadius: 5)],
                    ),
                    child: Text(
                      '$_displaySpeedKmh',
                      style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w900),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Positioned(
            right: 10,
            top: 150,
            child: SafeArea(child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _MapControl(icon: Icons.add, onPressed: _zoomIn),
                const SizedBox(height: 7),
                _MapControl(icon: Icons.remove, onPressed: _zoomOut),
                const SizedBox(height: 7),
                _MapControl(icon: Icons.my_location, onPressed: _goToMyLocation),
                const SizedBox(height: 7),
                _MapControl(icon: Icons.menu, onPressed: _openToolsScreen),
              ],
            )),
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
}).firstMatch(code);
          if (match != null && distance < nearestSpeedSign) {
            nearestSpeedSign = distance;
            signedLimit = int.tryParse(match.group(1)!);
          }
        }
      }

      if (nearestBump <= 20.0) {
        _speedBumpActive = true;
      } else if (nearestBump > 28.0) {
        _speedBumpActive = false;
      }
      if (nearestSchool <= 80.0) {
        _schoolZoneActive = true;
      } else if (nearestSchool > 95.0) {
        _schoolZoneActive = false;
      }

      int? limit;
      if (_speedBumpActive) {
        limit = 20;
      } else if (_schoolZoneActive) {
        limit = 40;
      } else if (signedLimit != null && nearestSpeedSign <= 35.0) {
        limit = signedLimit;
      } else {
        limit = roadLimit;
      }

      if (!mounted) return;
      if (actualSpeed != _displaySpeedKmh || limit != _displaySpeedLimitKmh) {
        setState(() {
          _displaySpeedKmh = actualSpeed;
          if (limit != null && limit > 0) _displaySpeedLimitKmh = limit;
        });
      }
    } catch (_) {
      if (!mounted) return;
      final actualSpeed = position.speed.isFinite
          ? (position.speed * 3.6).round().clamp(0, 250).toInt()
          : 0;
      if (actualSpeed != _displaySpeedKmh) {
        setState(() => _displaySpeedKmh = actualSpeed);
      }
    } finally {
      _speedLookupInProgress = false;
    }
  }

  Future<void> _updateUserPosition(Position position) async {
    if (!mounted) return;
    if (_isNavigating) {
      if (!position.accuracy.isFinite || position.accuracy > 35) return;
      // Match the native driver's GPS validity window and reject stale or
      // out-of-order fixes before route progress is changed.
      final timestampAge = DateTime.now().difference(position.timestamp).inMilliseconds;
      if (timestampAge > 30000 || timestampAge < -1000) return;
      final fixElapsed = _birdNowMs() - timestampAge;
      if (_birdLastFixElapsedMs > 0 && fixElapsed <= _birdLastFixElapsedMs) return;
    }
    setState(() => _currentPosition = position);
    unawaited(_refreshSpeedIndicators(position));
    if (!_hasCenteredOnLocation && _mapLoaded) {
      _hasCenteredOnLocation = true;
      await _mapController?.animateCamera(CameraUpdate.newCameraPosition(
        CameraPosition(target: LatLng(position.latitude, position.longitude), zoom: 15),
      ));
    }
    if (_isNavigating) {
      final routeLockedPoint = await _updateNavigationProgress(position);
      // Never feed raw parking/side-street GPS coordinates into the bird animation.
      if (routeLockedPoint != null && _lastRouteMatchDistanceMeters <= 40.0) {
        _acceptBirdGpsFix(position, routeLockedPoint);
      }
      return;
    }
    await _drawUserLocation();
    await _followUserCamera(position);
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
        circles.add(CircleOptions(
          geometry: LatLng(position.latitude, position.longitude),
          circleRadius: accuracyPixels, circleColor: '#4285F4',
          circleOpacity: 0.12, circleStrokeColor: '#4285F4',
          circleStrokeOpacity: 0.28, circleStrokeWidth: 1,
        ));
      }
      if (_selectedPoint != null && !_isPickingDestination) {
        circles.add(CircleOptions(
          geometry: _selectedPoint!, circleRadius: 11, circleColor: '#F2C94C',
          circleOpacity: 1, circleStrokeColor: '#11151B', circleStrokeWidth: 3,
        ));
      }
      if (circles.isNotEmpty) await controller.addCircles(circles);
      if (position != null) await _updateNavigationMarker(position);
    } catch (_) {}
  }

  double _bearingBetween(LatLng from, LatLng to) {
    final lat1 = from.latitude * math.pi / 180;
    final lat2 = to.latitude * math.pi / 180;
    final dLon = (to.longitude - from.longitude) * math.pi / 180;
    final y = math.sin(dLon) * math.cos(lat2);
    final x = math.cos(lat1) * math.sin(lat2) -
        math.sin(lat1) * math.cos(lat2) * math.cos(dLon);
    return (math.atan2(y, x) * 180 / math.pi + 360) % 360;
  }

  double _lastRouteMatchDistanceMeters = double.infinity;

  int _routeSearchEndIndex(int start) {
    if (_routePoints.length < 2) return start;
    final speed = _currentPosition?.speed ?? 0.0;
    final lookAheadMeters = (speed.isFinite ? speed * 3.0 + 80.0 : 150.0)
        .clamp(150.0, 250.0).toDouble();
    var coveredMeters = 0.0;
    var end = start;
    while (end < _routePoints.length - 2 && coveredMeters < lookAheadMeters) {
      final a = _routePoints[end];
      final b = _routePoints[end + 1];
      coveredMeters += Geolocator.distanceBetween(
        a.latitude, a.longitude, b.latitude, b.longitude,
      );
      end++;
    }
    return end;
  }

  LatLng _snapPositionToActiveRoute(Position position) {
    final raw = LatLng(position.latitude, position.longitude);
    if (!_isNavigating || _routePoints.length < 2) {
      _lastRouteMatchDistanceMeters = double.infinity;
      return raw;
    }
    final lastSegment = _routeProgressIndex.clamp(0, _routePoints.length - 2).toInt();
    // Search a distance-based forward window: dense route geometry must not
    // trap matching inside a fixed number of tiny segments.
    // Navigation progress remains monotonic; passed segments are never revisited.
    final start = lastSegment;
    final end = _routeSearchEndIndex(lastSegment);
    final latScale = 111320.0;
    final lonScale = 111320.0 * math.cos(position.latitude * math.pi / 180).abs().clamp(0.01, 1.0);
    var bestScore = double.infinity, bestDistance = double.infinity;
    var forwardMeters = 0.0;
    LatLng? bestPoint;
    var bestSegment = lastSegment, bestBearing = _navigationBearing;
    for (var i = start; i <= end; i++) {
      final a = _routePoints[i], b = _routePoints[i + 1];
      final segmentBearing = _bearingBetween(a, b);
      // Course can be unreliable while parked or in a parking area.
      // Do not reject the road projection solely because GPS heading disagrees.
      final ax = (a.longitude - position.longitude) * lonScale;
      final ay = (a.latitude - position.latitude) * latScale;
      final bx = (b.longitude - position.longitude) * lonScale;
      final by = (b.latitude - position.latitude) * latScale;
      final dx = bx - ax, dy = by - ay, lengthSquared = dx * dx + dy * dy;
      final t = lengthSquared < 0.01 ? 0.0 : (-(ax * dx + ay * dy) / lengthSquared).clamp(0.0, 1.0);
      final px = ax + t * dx, py = ay + t * dy;
      final distance = math.sqrt(px * px + py * py);
      final score = distance + forwardMeters * 0.08;
      if (score < bestScore) {
        bestScore = score; bestDistance = distance; bestSegment = i; bestBearing = segmentBearing;
        bestPoint = LatLng(position.latitude + py / latScale, position.longitude + px / lonScale);
      }
      forwardMeters += Geolocator.distanceBetween(
        a.latitude, a.longitude, b.latitude, b.longitude,
      );
    }
    _lastRouteMatchDistanceMeters = bestDistance;
    if (bestPoint == null || bestDistance > 40.0) return raw;
    _routeProgressIndex = bestSegment;
    _birdRouteSegmentIndex = bestSegment;
    _navigationBearing = bestBearing;
    return bestPoint;
  }

  final Stopwatch _birdClock = Stopwatch()..start();
  LatLng? _birdGpsAnchor;
  double _birdBearingTo = 0;
  int _birdLastFixElapsedMs = 0;
  int _birdRouteSegmentIndex = 0;
  int _lastRemainingRouteDrawMs = 0;
  bool _remainingRouteDrawInProgress = false;

  int _birdNowMs() => _birdClock.elapsedMilliseconds;

  LatLng _birdDestinationPoint(LatLng origin, double bearingDegrees, double distanceMeters) {
    const earthRadius = 6371000.0;
    final angular = distanceMeters / earthRadius, bearing = bearingDegrees * math.pi / 180;
    final lat1 = origin.latitude * math.pi / 180, lon1 = origin.longitude * math.pi / 180;
    final lat2 = math.asin(math.sin(lat1) * math.cos(angular) +
        math.cos(lat1) * math.sin(angular) * math.cos(bearing));
    final lon2 = lon1 + math.atan2(math.sin(bearing) * math.sin(angular) * math.cos(lat1),
        math.cos(angular) - math.sin(lat1) * math.sin(lat2));
    return LatLng(lat2 * 180 / math.pi, ((lon2 * 180 / math.pi + 540) % 360) - 180);
  }


  // Bake Taxi's native MapLibre interpolation: short prediction between fixes
  // and a 350 ms correction blend when a new GPS fix arrives.
  LatLng? _birdPositionAt(int nowMs) {
    final inertialPoint = _birdInertialPoint;
    if (inertialPoint != null &&
        nowMs >= _birdInertialAtMs &&
        nowMs - _birdInertialAtMs <= 200) {
      return inertialPoint;
    }
    final anchor = _birdGpsAnchor ?? _lastMarkerPoint;
    if (anchor == null) return null;
    final horizon = (_birdGpsFixIntervalMs + 400).clamp(0, 1500).toInt();
    final age = (nowMs - _birdGpsAnchorElapsedMs).clamp(0, horizon).toInt();
    final predicted = _birdSpeedMetersPerSecond >= 0.833
        ? _birdDestinationPoint(anchor, _birdHeading, _birdSpeedMetersPerSecond * age / 1000.0)
        : anchor;
    final correctionAge = (nowMs - _birdCorrectionStartedAtMs).clamp(0, 350).toInt();
    final correction = 1.0 - correctionAge / 350.0;
    return LatLng(predicted.latitude + _birdCorrectionLatitude * correction,
        predicted.longitude + _birdCorrectionLongitude * correction);
  }

  Future<void> _startBirdMotionFusion() async {
    _motionSubscription ??= _motionEvents.receiveBroadcastStream().listen(
      (dynamic event) {
        if (!_isNavigating || event is! Map) return;
        final latitude = (event['latitude'] as num?)?.toDouble();
        final longitude = (event['longitude'] as num?)?.toDouble();
        final bearing = (event['bearing'] as num?)?.toDouble();
        if (latitude == null || longitude == null || bearing == null ||
            !latitude.isFinite || !longitude.isFinite || !bearing.isFinite ||
            latitude < -90 || latitude > 90 || longitude < -180 || longitude > 180) return;
        final delta = ((bearing - _birdBearingTo + 540.0) % 360.0) - 180.0;
        if (delta.abs() >= 0.5) {
          _birdBearingTo = (_birdBearingTo + delta * 0.35 + 360.0) % 360.0;
          _birdHeading = _birdBearingTo;
        }
        _birdInertialPoint = LatLng(latitude, longitude);
        _birdInertialAtMs = _birdNowMs();
      },
      onError: (Object _) {},
    );
    try {
      await _motionChannel.invokeMethod<bool>('startMotionFusion');
    } catch (_) {}
  }

  void _stopBirdMotionFusion() {
    final subscription = _motionSubscription;
    _motionSubscription = null;
    if (subscription != null) unawaited(subscription.cancel());
    unawaited(_motionChannel.invokeMethod<void>('stopMotionFusion').catchError((_) {}));
    _birdInertialPoint = null;
    _birdInertialAtMs = 0;
  }

  void _acceptBirdGpsFix(Position position, LatLng target) {
    final now = _birdNowMs();
    final previousPosition = _birdGpsAnchor ?? _lastMarkerPoint;
    final reportedSpeed = position.speed.isFinite ? position.speed : 0.0;

    // Same standstill filter as the native driver: ignore sub-2 m GPS jitter
    // while moving slower than 3 km/h; do not invent speed from GPS displacement.
    if (previousPosition != null && reportedSpeed < 0.833) {
      final drift = Geolocator.distanceBetween(
        previousPosition.latitude, previousPosition.longitude,
        target.latitude, target.longitude,
      );
      if (drift < 2.0) return;
    }

    final timestampAge = DateTime.now().difference(position.timestamp).inMilliseconds;
    if (timestampAge > 30000 || timestampAge < -1000) return;
    final fixElapsed = now - timestampAge;
    if (_birdLastFixElapsedMs > 0 && fixElapsed <= _birdLastFixElapsedMs) return;

    if (_birdLastFixElapsedMs > 0 && fixElapsed > _birdLastFixElapsedMs) {
      _birdGpsFixIntervalMs = (fixElapsed - _birdLastFixElapsedMs).clamp(250, 2500).toInt();
    }

    final current = _birdPositionAt(now) ?? _lastMarkerPoint ?? target;
    _birdInertialPoint = null;
    _birdInertialAtMs = 0;
    unawaited(_motionChannel.invokeMethod<void>('motionGpsFix', {
      'latitude': position.latitude,
      'longitude': position.longitude,
      'accuracy': position.accuracy,
      'speed': reportedSpeed,
      'bearing': position.heading.isFinite &&
              position.heading >= 0 && position.heading <= 360
          ? position.heading
          : null,
      'timestamp': position.timestamp.millisecondsSinceEpoch,
    }).catchError((_) {}));
    final moving = reportedSpeed >= 0.833;
    final canRotate = moving && reportedSpeed >= 1.389;
    final hasGpsBearing = position.heading.isFinite &&
        position.heading >= 0 && position.heading <= 360;
    final nextBearing = !canRotate
        ? _birdBearingTo
        : (_lastRouteMatchDistanceMeters <= 40.0
            ? _navigationBearing
            : (hasGpsBearing ? position.heading : _birdBearingTo));
    final normalized = ((nextBearing % 360.0) + 360.0) % 360.0;

    if (canRotate) {
      final delta = ((normalized - _birdBearingTo + 540.0) % 360.0) - 180.0;
      if (delta.abs() >= 5.0) {
        _birdBearingTo = (_birdBearingTo + delta * 0.38 + 360.0) % 360.0;
      }
    }

    final ageAtReceipt = (now - fixElapsed).clamp(0, 1500).toInt();
    final baseAtNow = moving
        ? _birdDestinationPoint(target, normalized, reportedSpeed * ageAtReceipt / 1000.0)
        : current;
    _birdCorrectionLatitude = current.latitude - baseAtNow.latitude;
    _birdCorrectionLongitude = current.longitude - baseAtNow.longitude;
    _birdCorrectionStartedAtMs = now;

    // The native engine keeps the visible marker continuous while resetting
    // its GPS anchor; it never publishes the raw GPS point as an instant jump.
    _birdGpsAnchor = moving ? target : current;
    _birdGpsAnchorElapsedMs = fixElapsed;
    _birdSpeedMetersPerSecond = moving ? reportedSpeed : 0.0;
    if (moving) _birdHeading = _birdBearingTo;
    _birdLastFixElapsedMs = fixElapsed;

    if (_isNavigating) _startBirdFrameLoop();
  }

  Future<void> _setBirdViewportPadding(bool enabled) async {
    final controller = _mapController;
    if (controller == null || !_mapLoaded || _birdViewportPaddingApplied == enabled) return;
    final height = MediaQuery.sizeOf(context).height;
    final wasInProgress = _cameraFollowInProgress;
    _cameraFollowInProgress = true;
    try {
      // A 20% top inset shifts MapLibre's camera center to 60% of viewport height.
      await controller.setPadding(top: enabled ? height * 0.20 : 0.0, animated: false);
      _birdViewportPaddingApplied = enabled;
    } finally {
      _cameraFollowInProgress = wasInProgress;
    }
  }

  Future<void> _followBirdCamera(LatLng point, double bearing, double speed) async {
    final controller = _mapController;
    if (controller == null || !_mapLoaded || _cameraFollowPaused || _birdCameraUpdateInProgress) return;
    _birdCameraUpdateInProgress = true;
    try {
      await _setBirdViewportPadding(true);
      final speedKmh = speed.isFinite ? (speed * 3.6).clamp(0.0, 250.0) : 0.0;
      // Keep the normal 17.8 -> 15.7 speed range; add a small zoom-in
      // only when the active instruction is an actual upcoming turn.
      final baseZoom = 17.8 - 2.1 * (speedKmh / 60.0).clamp(0.0, 1.0);
      final instruction = _navigationInstruction.toLowerCase();
      final approachingTurn = instruction.contains('налево') ||
          instruction.contains('направо') || instruction.contains('развер') ||
          instruction.contains('съезд');
      final turnDistance = _distanceToNextManeuver;
      final turnZoom = approachingTurn && turnDistance > 0 && turnDistance < 400
          ? 0.55 * ((400.0 - turnDistance) / 400.0).clamp(0.0, 1.0)
          : 0.0;
      final zoom = (baseZoom + turnZoom).clamp(0.0, 17.8).toDouble();
      final cameraTargetBearing = _lastRouteMatchDistanceMeters <= 40.0
          ? _navigationBearing
          : bearing;
      final bearingDelta = ((cameraTargetBearing - _cameraBearing + 540.0) % 360.0) - 180.0;
      _cameraBearing = (_cameraBearing + bearingDelta * 0.75 + 360.0) % 360.0;
      const tilt = 45.0;
      _cameraFollowInProgress = true;
      try {
      await controller.animateCamera(
          CameraUpdate.newCameraPosition(CameraPosition(target: point, zoom: zoom, bearing: _cameraBearing, tilt: tilt)),
          duration: const Duration(milliseconds: 220),
        );
      } finally {
        _cameraFollowInProgress = false;
      }
    } finally {
      _birdCameraUpdateInProgress = false;
    }
  }

  LatLng _snapBirdEstimateToRemainingRoute(LatLng point) {
    if (_routePoints.length < 2) return point;
    final start = _birdRouteSegmentIndex.clamp(0, _routePoints.length - 2).toInt();
    final end = _routeSearchEndIndex(start);
    const latScale = 111320.0;
    final lonScale = 111320.0 * math.cos(point.latitude * math.pi / 180).abs().clamp(0.01, 1.0);
    var bestDistance = double.infinity;
    LatLng? bestPoint;
    for (var i = start; i <= end; i++) {
      final a = _routePoints[i], b = _routePoints[i + 1];
      final ax = (a.longitude - point.longitude) * lonScale, ay = (a.latitude - point.latitude) * latScale;
      final bx = (b.longitude - point.longitude) * lonScale, by = (b.latitude - point.latitude) * latScale;
      final dx = bx - ax, dy = by - ay, lengthSquared = dx * dx + dy * dy;
      final t = lengthSquared < 0.01 ? 0.0 : (-(ax * dx + ay * dy) / lengthSquared).clamp(0.0, 1.0);
      final px = ax + t * dx, py = ay + t * dy;
      final distance = math.sqrt(px * px + py * py);
      if (distance < bestDistance) {
        bestDistance = distance;
        bestPoint = LatLng(point.latitude + py / latScale, point.longitude + px / lonScale);
      }
    }
    return bestDistance <= 40.0 ? (bestPoint ?? point) : (_lastMarkerPoint ?? point);
  }

  void _startBirdFrameLoop() {
    if (_birdFrameLoopActive) return;
    _birdFrameLoopActive = true;
    _scheduleBirdFrame();
  }

  void _scheduleBirdFrame() {
    if (!_birdFrameLoopActive) return;
    _birdFrameCallbackId = SchedulerBinding.instance.scheduleFrameCallback((_) {
      _birdFrameCallbackId = null;
      if (!_birdFrameLoopActive) return;
      unawaited(_renderBirdFrame());
      _scheduleBirdFrame();
    });
  }

  Future<void> _renderBirdFrame() async {
    final controller = _mapController;
    if (!mounted || !_isNavigating || !_birdStyleReady || controller == null || !_mapLoaded ||
        _birdFrameRenderInProgress) return;
    final now = _birdNowMs();
    if (_birdLastFixElapsedMs > 0 && now - _birdLastFixElapsedMs > 5000) {
      _stopBirdFrameLoop();
      return;
    }
    // MapLibre source updates are capped at 20 Hz; the scheduler callback
    // itself may run at display refresh rate.
    if (now - _birdLastSourceUpdateMs < 50) return;
    final estimate = _birdPositionAt(now);
    if (estimate == null) return;
    final point = _snapBirdEstimateToRemainingRoute(estimate);
    _birdFrameRenderInProgress = true;
    try {
      await controller.setGeoJsonSource('bake-navigation-bird-source', {
        'type': 'Feature', 'properties': {'bearing': _birdBearingTo},
        'geometry': {'type': 'Point', 'coordinates': [point.longitude, point.latitude]},
      });
      _birdLastSourceUpdateMs = now;
      _lastMarkerPoint = point;
      if (now - _lastRemainingRouteDrawMs >= 1000 &&
          !_remainingRouteDrawInProgress) {
        _lastRemainingRouteDrawMs = now;
        _remainingRouteDrawInProgress = true;
        unawaited(_drawRouteLine(remainingOnly: true).whenComplete(() {
          _remainingRouteDrawInProgress = false;
        }));
      }
      if (!_cameraFollowPaused && now - _birdLastCameraUpdateMs >= 250) {
        _birdLastCameraUpdateMs = now;
        unawaited(_followBirdCamera(point, _birdBearingTo, _birdSpeedMetersPerSecond));
      }
    } catch (error) {
      debugPrint('BAKE MAPS bird frame failed: $error');
    } finally {
      _birdFrameRenderInProgress = false;
    }
  }

  Future<void> _ensureNavigationBirdLayer() async {
    if (_birdStyleReady) return;
    final pending = _birdLayerSetupFuture;
    if (pending != null) {
      await pending;
      return;
    }
    final setup = _createNavigationBirdLayer();
    _birdLayerSetupFuture = setup;
    try {
      await setup;
    } finally {
      if (identical(_birdLayerSetupFuture, setup)) _birdLayerSetupFuture = null;
    }
  }

  Future<void> _createNavigationBirdLayer() async {
    final controller = _mapController;
    if (controller == null || !_mapLoaded) return;
    final sources = await controller.getSourceIds();
    if (!sources.contains('bake-navigation-bird-source')) {
      await controller.addGeoJsonSource('bake-navigation-bird-source', {
        'type': 'FeatureCollection', 'features': <Map<String, dynamic>>[],
      });
    }
    final layers = await controller.getLayerIds();
    if (!layers.contains('bake-navigation-bird-layer')) {
      await controller.addSymbolLayer(
        'bake-navigation-bird-source', 'bake-navigation-bird-layer',
        const SymbolLayerProperties(
          iconImage: 'bake_navigation_arrow', iconSize: 1.90, iconRotate: 0,
          iconRotationAlignment: 'viewport', iconPitchAlignment: 'viewport',
          iconAnchor: 'center', iconAllowOverlap: true, iconIgnorePlacement: true,
        ),
      );
    }
    _birdStyleReady = true;
  }

  void _stopBirdFrameLoop() {
    _birdFrameLoopActive = false;
    final callbackId = _birdFrameCallbackId;
    if (callbackId != null) SchedulerBinding.instance.cancelFrameCallbackWithId(callbackId);
    _birdFrameCallbackId = null;
  }

  Future<void> _updateNavigationMarker(Position position, {LatLng? forcedPoint}) async {
    final controller = _mapController;
    if (controller == null || !_mapLoaded) return;
    final rawPoint = LatLng(position.latitude, position.longitude);
    var point = forcedPoint ?? (_isNavigating ? _snapPositionToActiveRoute(position) : rawPoint);
    var snappedToRoadGraph = false;
    if (!_isNavigating && forcedPoint == null) {
      try {
        // Load the offline road graph before attempting the idle GPS road lock.
        if (!_isGraphReady) {
          final status = await _routerChannel.invokeMapMethod<String, dynamic>('initRouter');
          _isGraphReady = status?['ready'] == true;
        }
        if (_isGraphReady) {
          final movingHeading = position.speed >= 0.8 &&
              position.heading.isFinite && position.heading >= 0 && position.heading <= 360;
          final snap = await _routerChannel.invokeMapMethod<String, dynamic>(
            'snapToRoad',
            {
              'latitude': position.latitude,
              'longitude': position.longitude,
              'maxDistanceMeters': 40.0,
              // Apply direction filtering only when the real speed reaches its native threshold.
              'bearing': movingHeading ? position.heading : null,
              'speedKmh': movingHeading ? (position.speed * 3.6).clamp(0.0, 250.0) : 0.0,
            },
          );
          final latitude = (snap?['latitude'] as num?)?.toDouble();
          final longitude = (snap?['longitude'] as num?)?.toDouble();
          final distance = (snap?['distanceMeters'] as num?)?.toDouble();
          final bearing = (snap?['bearing'] as num?)?.toDouble();
          if (latitude != null && longitude != null && distance != null &&
              distance.isFinite && distance <= 40.0) {
            point = LatLng(latitude, longitude);
            snappedToRoadGraph = true;
            if (bearing != null && bearing.isFinite) _navigationBearing = bearing;
          }
        }
      } catch (_) {}
      // Never display the raw parking GPS as the vehicle position. If the
      // current fix cannot be matched, retain the last road-locked position.
      if (!snappedToRoadGraph) {
        final lastRoadPoint = _lastMarkerPoint;
        if (lastRoadPoint != null) {
          point = lastRoadPoint;
        } else {
          return;
        }
      }
    }

    final previous = _previousGpsPoint;
    if (!_isNavigating && !snappedToRoadGraph) {
      if (position.speed > 0.8 && position.heading.isFinite) {
        _navigationBearing = position.heading;
      } else if (previous != null &&
          Geolocator.distanceBetween(previous.latitude, previous.longitude,
              rawPoint.latitude, rawPoint.longitude) > 2) {
        _navigationBearing = _bearingBetween(previous, rawPoint);
      }
    }
    _previousGpsPoint = rawPoint;

    if (_isNavigating && forcedPoint == null && _lastMarkerPoint != null) {
      // A live GPS fix only resets the prediction anchor; it must not teleport
      // the visible symbol to the raw fix. The frame loop renders the corrected estimate.
      _acceptBirdGpsFix(position, point);
      return;
    }

    // One marker implementation for idle, route preview and active navigation:
    // the same GeoJSON source + SymbolLayer used by BAKE Taxi Driver.
    await _ensureNavigationBirdLayer();
    if (!_birdStyleReady) return;
    await controller.setGeoJsonSource('bake-navigation-bird-source', {
      'type': 'Feature',
      'properties': {'bearing': _navigationBearing},
      'geometry': {'type': 'Point', 'coordinates': [point.longitude, point.latitude]},
    });

    if (forcedPoint != null || _lastMarkerPoint == null || !_isNavigating) {
      _stopBirdFrameLoop();
      _lastMarkerPoint = point;
      _birdGpsAnchor = point;
      _birdLastFixElapsedMs = _birdNowMs();
      _birdRouteSegmentIndex = 0;
      return;
    }

    _acceptBirdGpsFix(position, point);
  }

  Future<void> _registerNavigationArrow() async {
    final controller = _mapController;
    if (controller == null) return;
    const size = 64.0;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    final path = ui.Path()
      ..moveTo(32, 3)
      ..quadraticBezierTo(38, 20, 55, 57)
      ..lineTo(32, 46)
      ..lineTo(9, 57)
      ..quadraticBezierTo(26, 20, 32, 3)
      ..close();
    canvas.drawPath(path, ui.Paint()
      ..color = const ui.Color(0xFFFFFFFF)
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = 14
      ..strokeJoin = ui.StrokeJoin.round);
    canvas.drawPath(path, ui.Paint()
      ..color = const ui.Color(0xFF061B3A)
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = 8
      ..strokeJoin = ui.StrokeJoin.round);
    canvas.drawPath(path, ui.Paint()
      ..color = const ui.Color(0xFF123F78)
      ..style = ui.PaintingStyle.fill);
    final highlight = ui.Path()
      ..moveTo(32, 12)
      ..lineTo(32, 39)
      ..lineTo(45, 48)
      ..close();
    canvas.drawPath(highlight, ui.Paint()
      ..color = const ui.Color(0xFF285B96)
      ..style = ui.PaintingStyle.fill);
    final picture = recorder.endRecording();
    final image = await picture.toImage(size.toInt(), size.toInt());
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    picture.dispose();
    image.dispose();
    if (data != null) {
      await controller.addImage('bake_navigation_arrow', data.buffer.asUint8List());
    }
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

  void _scheduleAddressAutocomplete(String value) {
    _addressSearchDebounce?.cancel();
    final query = value.trim();
    if (query.length < 3) {
      setState(() {
        _addressResults = [];
        _isSearchingAddress = false;
      });
      return;
    }
    _addressSearchDebounce = Timer(const Duration(milliseconds: 500), () {
      if (!mounted || _searchController.text.trim() != query) return;
      if (_isSearchingAddress) {
        _scheduleAddressAutocomplete(query);
        return;
      }
      _searchAddress(keepFocus: true);
    });
  }

  Future<void> _searchAddress({bool keepFocus = false}) async {
    final query = _searchController.text.trim();
    if (query.length < 3 || _isSearchingAddress) return;
    if (!keepFocus) FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _isSearchingAddress = true);
    await _loadSharedEdits();
    await _loadGeocoderGeoJson();
    final manualAndGeoJsonResults = _localAddressResults(query);
    List<Map<String, dynamic>> offlineResults = [];
    try {
      offlineResults = await BakeOfflineGeocoder.instance.search(
        query,
        userLat: _currentPosition?.latitude,
        userLon: _currentPosition?.longitude,
        limit: 40,
      );
    } catch (_) {}
    final localResults = <Map<String, dynamic>>[
      ...manualAndGeoJsonResults,
      ...offlineResults,
    ];
    if (!mounted) return;
    if (localResults.isNotEmpty) {
      if (mounted) setState(() {
        _addressResults = localResults;
        _isSearchingAddress = false;
      });
      return;
    }
    final photonQuery = _normalizeMicrodistrictQuery(query);
    setState(() => _addressResults = []);
    if (!await _hasInternetAccess()) {
      if (mounted) setState(() => _isSearchingAddress = false);
      return;
    }
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
    try {
      var merged = <Map<String, dynamic>>[];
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
      final localMatches = merged.where((item) => item['properties'] is Map && (item['properties'] as Map)['local'] == true).toList();
      final externalMatches = merged.where((item) => item['properties'] is! Map || (item['properties'] as Map)['local'] != true).toList()
        ..sort((a, b) => _distanceToFeature(a).compareTo(_distanceToFeature(b)));
      setState(() => _addressResults = [...localMatches, ...externalMatches.take(30)]);
      if (merged.isEmpty) _showMessage('Адрес не найден. Уточните улицу и номер дома.');
    } catch (error) {
      if (mounted) {
        setState(() => _addressResults = localResults);
        if (localResults.isEmpty) _showMessage('Поиск адреса недоступен: $error');
      }
    } finally {
      client.close(force: true);
      if (mounted) {
        setState(() => _isSearchingAddress = false);
        final latestQuery = _searchController.text.trim();
        if (latestQuery.length >= 3 && latestQuery != query) {
          _scheduleAddressAutocomplete(latestQuery);
        }
      }
    }
  }

  String _addressLabel(Map<String, dynamic> feature) {
    final p = feature['properties'] as Map<String, dynamic>? ?? {};
    final displayTitle = (p['display_title'] ?? '').toString().trim();
    if (displayTitle.isNotEmpty) return displayTitle;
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

  String _tappedStreetLabel(Map<String, dynamic> properties) {
    final displayTitle = (properties['display_title'] ?? '').toString().trim();
    if (displayTitle.isNotEmpty) return displayTitle;
    final address = properties['address'] is Map
        ? properties['address'] as Map<String, dynamic>
        : properties;
    final street = (address['street'] ?? address['road'] ?? properties['name'] ?? '').toString().trim();
    final house = (address['housenumber'] ?? address['house_number'] ?? '').toString().trim();
    final district = (address['district'] ?? address['suburb'] ?? address['neighbourhood'] ?? '').toString().trim();
    final city = (address['city'] ?? address['town'] ?? address['village'] ?? '').toString().trim();
    return [street, house, district, city]
        .where((value) => value.isNotEmpty)
        .toSet()
        .join(', ');
  }

  Map<String, dynamic>? _nearestGeometryMatch(dynamic geometry, LatLng point) {
    if (geometry is! Map) return null;
    final type = geometry['type']?.toString() ?? '';
    final coordinates = geometry['coordinates'];
    final longitudeScale = 111320.0 *
        math.cos(point.latitude * math.pi / 180).abs().clamp(0.01, 1.0);
    const latitudeScale = 110540.0;
    var bestDistance = double.infinity;
    List<double>? bestCoordinates;

    bool isPosition(dynamic value) =>
        value is List && value.length >= 2 && value[0] is num && value[1] is num;

    List<List<double>> positions(dynamic value) {
      if (value is! List) return [];
      return value.where(isPosition).map((item) => <double>[
        (item[0] as num).toDouble(),
        (item[1] as num).toDouble(),
      ]).toList();
    }

    void considerPoint(dynamic value) {
      if (!isPosition(value)) return;
      final longitude = (value[0] as num).toDouble();
      final latitude = (value[1] as num).toDouble();
      final dx = (longitude - point.longitude) * longitudeScale;
      final dy = (latitude - point.latitude) * latitudeScale;
      final distance = math.sqrt(dx * dx + dy * dy);
      if (distance < bestDistance) {
        bestDistance = distance;
        bestCoordinates = [longitude, latitude];
      }
    }

    void considerLine(dynamic value) {
      final line = positions(value);
      if (line.isEmpty) return;
      if (line.length == 1) {
        considerPoint(line.first);
        return;
      }
      for (var i = 0; i < line.length - 1; i++) {
        final a = line[i];
        final b = line[i + 1];
        final ax = (a[0] - point.longitude) * longitudeScale;
        final ay = (a[1] - point.latitude) * latitudeScale;
        final bx = (b[0] - point.longitude) * longitudeScale;
        final by = (b[1] - point.latitude) * latitudeScale;
        final dx = bx - ax;
        final dy = by - ay;
        final lengthSquared = dx * dx + dy * dy;
        final t = lengthSquared < 0.0001
            ? 0.0
            : (-(ax * dx + ay * dy) / lengthSquared).clamp(0.0, 1.0);
        final projectedX = ax + t * dx;
        final projectedY = ay + t * dy;
        final distance = math.sqrt(
          projectedX * projectedX + projectedY * projectedY,
        );
        if (distance < bestDistance) {
          bestDistance = distance;
          bestCoordinates = [
            point.longitude + projectedX / longitudeScale,
            point.latitude + projectedY / latitudeScale,
          ];
        }
      }
    }

    bool pointInsideRing(List<List<double>> ring) {
      if (ring.length < 3) return false;
      var inside = false;
      for (var i = 0, j = ring.length - 1; i < ring.length; j = i++) {
        final xi = ring[i][0], yi = ring[i][1];
        final xj = ring[j][0], yj = ring[j][1];
        if (((yi > point.latitude) != (yj > point.latitude)) &&
            point.longitude < (xj - xi) * (point.latitude - yi) / (yj - yi) + xi) {
          inside = !inside;
        }
      }
      return inside;
    }

    void considerPolygon(dynamic value) {
      if (value is! List || value.isEmpty) return;
      final rings = value.whereType<List>().map(positions)
          .where((ring) => ring.length >= 2).toList();
      if (rings.isEmpty) return;
      for (final ring in rings) {
        considerLine(ring);
      }
      final insideOuter = pointInsideRing(rings.first);
      final insideHole = rings.skip(1).any(pointInsideRing);
      if (insideOuter && !insideHole) {
        bestDistance = 0;
        bestCoordinates = [point.longitude, point.latitude];
      }
    }

    switch (type) {
      case 'Point':
        considerPoint(coordinates);
        break;
      case 'MultiPoint':
        if (coordinates is List) {
          for (final item in coordinates) {
            considerPoint(item);
          }
        }
        break;
      case 'LineString':
        considerLine(coordinates);
        break;
      case 'MultiLineString':
        if (coordinates is List) {
          for (final line in coordinates) {
            considerLine(line);
          }
        }
        break;
      case 'Polygon':
        considerPolygon(coordinates);
        break;
      case 'MultiPolygon':
        if (coordinates is List) {
          for (final polygon in coordinates) {
            considerPolygon(polygon);
          }
        }
        break;
      case 'GeometryCollection':
        final geometries = geometry['geometries'];
        if (geometries is List) {
          for (final child in geometries) {
            final match = _nearestGeometryMatch(child, point);
            final distance = (match?['distance_m'] as num?)?.toDouble() ??
                double.infinity;
            if (distance < bestDistance) {
              bestDistance = distance;
              bestCoordinates = (match?['coordinates'] as List?)?.cast<double>();
            }
          }
        }
        break;
    }

    if (bestCoordinates == null || !bestDistance.isFinite) return null;
    return {
      'distance_m': bestDistance,
      'coordinates': bestCoordinates,
    };
  }

  Map<String, dynamic>? _localAddressAtPoint(LatLng point, {required bool exactOnly}) {
    Map<String, dynamic>? nearest;
    var nearestDistance = exactOnly ? 60.0 : 250.0;
    var nearestPriority = -1;
    final candidates = <Map<String, dynamic>>[..._sharedFeatures, ..._bundledGeocoderFeatures];
    for (final feature in candidates) {
      final properties = feature['properties'];
      if (properties is! Map) continue;
      final kind = (properties['kind'] ?? properties['class'] ?? '').toString().toLowerCase();
      final hasNumber = [
        properties['number'], properties['housenumber'], properties['house_number'],
      ].any((value) => value != null && value.toString().trim().isNotEmpty);
      final isPoi = const {'poi', 'school', 'hospital', 'clinic', 'mosque', 'market', 'mall', 'shop', 'government', 'council'}
          .contains(kind) || properties['amenity'] != null || properties['shop'] != null;
      final isExact = hasNumber || kind == 'house_number' || kind == 'house' || isPoi;
      final isFallback = const {'street', 'road', 'suburb', 'neighbourhood', 'neighborhood', 'quarter'}
          .contains(kind) || properties['highway'] != null;
      if (exactOnly ? !isExact : (!isFallback || isExact)) continue;

      final match = _nearestGeometryMatch(feature['geometry'], point);
      if (match == null) continue;
      final coordinates = (match['coordinates'] as List).cast<double>();
      final distance = (match['distance_m'] as num).toDouble();
      final isRoad = kind == 'street' || kind == 'road' || properties['highway'] != null;
      final priority = exactOnly ? 1 : (isRoad ? 1 : 0);
      if (priority < nearestPriority ||
          (priority == nearestPriority && distance > nearestDistance)) continue;

      final localProperties = Map<String, dynamic>.from(properties);
      localProperties['name'] ??= localProperties['name:ru'] ?? localProperties['name:kk'];
      localProperties['housenumber'] ??= localProperties['number'] ?? localProperties['house_number'];
      localProperties['distance_m'] = distance;
      localProperties['local'] = true;
      localProperties['source'] ??= 'BAKE ADMIN / GeoJSON';
      if (_tappedStreetLabel(localProperties).isEmpty) continue;
      nearestPriority = priority;
      nearestDistance = distance;
      nearest = {
        'type': 'Feature',
        'properties': localProperties,
        'geometry': {'type': 'Point', 'coordinates': coordinates},
      };
    }
    return nearest;
  }

  Future<String?> _resolveTappedStreet(LatLng point) async {
    await _loadGeocoderGeoJson();
    final hasInternet = await _hasInternetAccess();
    if (!hasInternet) {
    Map<String, dynamic>? offline;
    try {
      offline = await BakeOfflineGeocoder.instance.reverseGeocode(point.latitude, point.longitude);
    } catch (_) {}
    if (offline != null) {
      final kind = ((offline['properties'] as Map<String, dynamic>)['kind'] ?? '').toString().toLowerCase();
      if (kind == 'street' || kind == 'road') {
        return _tappedStreetLabel(offline['properties'] as Map<String, dynamic>);
      }
    }
    final localFallback = _localAddressAtPoint(point, exactOnly: false);
    if (localFallback != null) {
      final localProperties = localFallback['properties'] as Map<String, dynamic>;
      final localKind = (localProperties['kind'] ?? localProperties['class'] ?? '')
          .toString().toLowerCase();
      final localIsArea = const {
        'suburb', 'neighbourhood', 'neighborhood', 'quarter',
      }.contains(localKind);
      if (offline != null) {
        final offlineProperties = offline['properties'] as Map<String, dynamic>;
        final offlineKind = (offlineProperties['kind'] ?? '').toString().toLowerCase();
        final offlineIsStreet = offlineKind == 'street' || offlineKind == 'road';
        final localDistance = (localProperties['distance_m'] as num?)?.toDouble() ??
            double.infinity;
        final offlineDistance = (offlineProperties['distance_m'] as num?)?.toDouble() ??
            double.infinity;
        if (offlineIsStreet && (localIsArea || offlineDistance <= localDistance)) {
          final offlineLabel = _tappedStreetLabel(offlineProperties);
          if (offlineLabel.isNotEmpty) return offlineLabel;
        }
      }
      return _tappedStreetLabel(localProperties);
    }
    final localExact = _localAddressAtPoint(point, exactOnly: true);
    if (localExact != null) {
      return _tappedStreetLabel(localExact['properties'] as Map<String, dynamic>);
    }
    if (offline != null) {
      return _tappedStreetLabel(offline['properties'] as Map<String, dynamic>);
    }
    }
    if (!hasInternet) return null;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    final lat = point.latitude.toString();
    final lon = point.longitude.toString();
    try {
      // 1. Photon: primary reverse-geocoder.
      try {
        final uri = Uri.https('photon.komoot.io', '/reverse/', {
          'lat': lat, 'lon': lon, 'lang': 'ru',
        });
        final request = await client.getUrl(uri).timeout(const Duration(seconds: 8));
        request.headers.set(HttpHeaders.userAgentHeader, 'BAKE-MAPS/1.0');
        request.headers.set(HttpHeaders.acceptLanguageHeader, 'ru,kk,en;q=0.8');
        final response = await request.close().timeout(const Duration(seconds: 8));
        if (response.statusCode == HttpStatus.ok) {
          final data = jsonDecode(await response.transform(utf8.decoder).join())
              as Map<String, dynamic>;
          final features = data['features'] as List<dynamic>? ?? [];
          Map<String, dynamic>? nearestRoad;
          var nearestRoadDistance = double.infinity;
          for (final item in features.whereType<Map<String, dynamic>>()) {
            final properties = item['properties'] as Map<String, dynamic>? ?? {};
            final osmKey = (properties['osm_key'] ?? '').toString().toLowerCase();
            final kind = (properties['kind'] ?? properties['type'] ?? '').toString().toLowerCase();
            final isRoad = osmKey == 'highway' || kind == 'street' || kind == 'road';
            if (!isRoad) continue;
            final match = _nearestGeometryMatch(item['geometry'], point);
            if (match == null) continue;
            final distance = (match['distance_m'] as num).toDouble();
            if (distance < nearestRoadDistance) {
              nearestRoadDistance = distance;
              nearestRoad = properties;
            }
          }
          if (nearestRoad != null) {
            final label = _tappedStreetLabel(nearestRoad);
            if (label.isNotEmpty) return label;
          }
        }
      } catch (_) {}

      // 2. Overpass: find a named road close to the exact tapped coordinates.
      try {
        final query = '[out:json][timeout:8];way(around:60,$lat,$lon)["highway"]["name"];out tags geom;';
        final uri = Uri.https('overpass-api.de', '/api/interpreter');
        final request = await client.postUrl(uri).timeout(const Duration(seconds: 8));
        request.headers.set(HttpHeaders.userAgentHeader, 'BAKE-MAPS/1.0');
        request.headers.contentType = ContentType.text;
        request.write(query);
        final response = await request.close().timeout(const Duration(seconds: 10));
        if (response.statusCode == HttpStatus.ok) {
          final data = jsonDecode(await response.transform(utf8.decoder).join())
              as Map<String, dynamic>;
          final elements = data['elements'] as List<dynamic>? ?? [];
          Map<String, dynamic>? nearest;
          var nearestDistance = double.infinity;
          for (final item in elements.whereType<Map<String, dynamic>>()) {
            final tags = item['tags'] as Map<String, dynamic>? ?? {};
            final name = (tags['name'] ?? '').toString().trim();
            final geometry = item['geometry'] as List<dynamic>? ?? [];
            if (name.isEmpty || geometry.length < 2) continue;
            final coordinates = geometry.whereType<Map<String, dynamic>>()
                .map((node) => <double>[
                  (node['lon'] as num).toDouble(),
                  (node['lat'] as num).toDouble(),
                ]).toList();
            final match = _nearestGeometryMatch(
              {'type': 'LineString', 'coordinates': coordinates},
              point,
            );
            if (match == null) continue;
            final distance = (match['distance_m'] as num).toDouble();
            if (distance < nearestDistance) {
              nearestDistance = distance;
              nearest = Map<String, dynamic>.from(tags);
            }
          }
          if (nearest != null) {
            final label = _tappedStreetLabel(nearest);
            if (label.isNotEmpty) return label;
          }
        }
      } catch (_) {}

      // 3. Nominatim: final fallback.
      try {
        final uri = Uri.https('nominatim.openstreetmap.org', '/reverse', {
          'lat': lat,
          'lon': lon,
          'format': 'jsonv2',
          'addressdetails': '1',
          'zoom': '18',
          'accept-language': 'ru,kk,en',
        });
        final request = await client.getUrl(uri).timeout(const Duration(seconds: 8));
        request.headers.set(HttpHeaders.userAgentHeader, 'BAKE-MAPS/1.0 (reverse geocoding)');
        request.headers.set(HttpHeaders.acceptLanguageHeader, 'ru,kk,en;q=0.8');
        final response = await request.close().timeout(const Duration(seconds: 10));
        if (response.statusCode == HttpStatus.ok) {
          final data = jsonDecode(await response.transform(utf8.decoder).join())
              as Map<String, dynamic>;
          final label = _tappedStreetLabel(
            data['address'] as Map<String, dynamic>? ?? {},
          );
          if (label.isNotEmpty) return label;
        }
      } catch (_) {}
      return null;
    } finally {
      client.close(force: true);
    }
  }

  void _startDestinationPicking() {
    if (_selectedPoint == null || _isNavigating || _isBuildingRoute) return;
    _rebuildRouteAfterDestinationMove = _routePoints.length > 1;
    setState(() {
      _isPickingDestination = true;
      _pendingDestinationPoint = _selectedPoint;
    });
    _drawUserLocation();
  }

  Future<void> _cancelDestinationPicking() async {
    final originalPoint = _selectedPoint;
    setState(() {
      _isPickingDestination = false;
      _pendingDestinationPoint = null;
    });
    await _drawUserLocation();
    if (originalPoint != null) {
      await _mapController?.animateCamera(CameraUpdate.newCameraPosition(
        CameraPosition(target: originalPoint, zoom: _currentZoom < 16 ? 17 : _currentZoom),
      ));
    }
  }

  Future<void> _confirmDestinationPicking() async {
    final controller = _mapController;
    if (controller == null) return;
    await controller.waitUntilMapIsIdleAfterMovement();
    if (!mounted || !_isPickingDestination) return;
    final camera = await controller.queryCameraPosition();
    final point = camera?.target ?? _pendingDestinationPoint;
    if (point == null) {
      _showMessage('Не удалось определить новую точку. Передвиньте карту ещё раз.');
      return;
    }
    final rebuildRoute = _rebuildRouteAfterDestinationMove;
    setState(() {
      _isPickingDestination = false;
      _pendingDestinationPoint = null;
      _rebuildRouteAfterDestinationMove = false;
    });
    await _showSelectedPoint(point);
    if (rebuildRoute && mounted) await _buildRoute();
  }

  Future<void> _showSelectedPoint(LatLng point, {String? address}) async {
    if (!mounted) return;
    _routeRequestId++;
    _stopBirdFrameLoop();
    _stopBirdMotionFusion();
    _routeAlternatives = [];
    _selectedRouteIndex = 0;
    await _setBirdViewportPadding(false);
    await _clearRouteLine();
    final controller = _mapController;
    if (controller != null && _mapLoaded) {
      try {
        final ids = await controller.getSourceIds();
        if (ids.contains('bake-navigation-bird-source')) {
          await controller.setGeoJsonSource('bake-navigation-bird-source', {
            'type': 'FeatureCollection', 'features': <Map<String, dynamic>>[],
          });
        }
      } catch (_) {}
    }
    setState(() {
      _selectedPoint = point;
      _selectedAddress = address ?? 'Определяем адрес…';
      _routeDistanceKm = null;
      _routeDurationMinutes = null;
      _routePoints = [];
      _destinationRoadPoint = null;
      _navigationSteps = [];
      _isNavigating = false;
      _navigationInstruction = '';
      _navigationRoadName = '';
      _navigationStepIndex = 0;
      _routeProgressIndex = 0;
      _isBuildingRoute = false;
      _isRerouting = false;
      _isResolvingPoint = address == null;
    });
    await _mapController?.animateCamera(
      CameraUpdate.newCameraPosition(CameraPosition(target: point, zoom: 17)),
    );
    await _drawUserLocation();
    if (address != null) return;
    final label = await _resolveTappedStreet(point);
    if (!mounted) return;
    setState(() {
      _selectedAddress = label ?? 'Улица не найдена рядом с точкой';
      _isResolvingPoint = false;
    });
  }

  String _maneuverInstruction(Map<String, dynamic> step) {
    final maneuver = step['maneuver'] as Map<String, dynamic>? ?? {};
    final type = (maneuver['type'] ?? '').toString();
    final modifier = (maneuver['modifier'] ?? '').toString();
    final name = (step['name'] ?? '').toString().trim();
    final exit = maneuver['exit'];
    String direction;
    switch (modifier) {
      case 'left': direction = 'налево'; break;
      case 'right': direction = 'направо'; break;
      case 'slight left': direction = 'плавно налево'; break;
      case 'slight right': direction = 'плавно направо'; break;
      case 'sharp left': direction = 'резко налево'; break;
      case 'sharp right': direction = 'резко направо'; break;
      case 'uturn': direction = 'развернитесь'; break;
      default: direction = 'прямо';
    }
    String instruction;
    switch (type) {
      case 'depart': instruction = 'Начните движение'; break;
      case 'arrive': instruction = 'Вы прибыли в пункт назначения'; break;
      case 'turn':
      case 'end of road':
      case 'fork':
      case 'merge':
      case 'on ramp':
      case 'off ramp':
        instruction = direction == 'прямо' ? 'Продолжайте движение прямо' : 'Поверните $direction';
        break;
      case 'roundabout':
      case 'rotary':
      case 'roundabout turn':
        instruction = exit is num ? 'На круговом движении используйте ${exit.toInt()}-й съезд' : 'На круговом движении поверните';
        break;
      case 'new name':
      case 'continue':
      case 'notification': instruction = 'Продолжайте движение'; break;
      default: instruction = 'Продолжайте движение';
    }
    if (name.isNotEmpty && type != 'arrive' && type != 'depart') {
      instruction = '$instruction по улице $name';
    }
    return instruction;
  }

  Future<void> _clearRouteLine() async {
    final controller = _mapController;
    if (controller == null || !_mapLoaded) return;
    final sourceIds = await controller.getSourceIds();
    for (final sourceId in ['bake-active-route-source', 'bake-alternative-routes-source']) {
      if (sourceIds.contains(sourceId)) {
        await controller.setGeoJsonSource(sourceId, {
          'type': 'FeatureCollection',
          'features': <Map<String, dynamic>>[],
        });
      }
    }
  }

  Future<void> _drawAlternativeRouteLines() async {
    final controller = _mapController;
    if (controller == null || !_mapLoaded || _routeAlternatives.length < 2) return;
    const sourceId = 'bake-alternative-routes-source';
    final sourceIds = await controller.getSourceIds();
    if (!sourceIds.contains(sourceId)) {
      await controller.addGeoJsonSource(sourceId, {
        'type': 'FeatureCollection',
        'features': <Map<String, dynamic>>[],
      });
    }
    final layerIds = await controller.getLayerIds();
    if (!layerIds.contains('bake-alternative-routes-line')) {
      await controller.addLineLayer(
        sourceId,
        'bake-alternative-routes-line',
        const LineLayerProperties(
          lineColor: '#8492A6', lineWidth: 7, lineOpacity: 0.82,
          lineCap: 'round', lineJoin: 'round',
        ),
        belowLayerId: layerIds.contains('road-labels') ? 'road-labels' : null,
      );
    }
    final features = <Map<String, dynamic>>[];
    for (var index = 1; index < _routeAlternatives.length; index++) {
      final points = _routeAlternatives[index]['points'] as List<LatLng>;
      if (points.length < 2) continue;
      features.add({
        'type': 'Feature',
        'properties': {'kind': 'alternative', 'routeIndex': index},
        'geometry': {
          'type': 'LineString',
          'coordinates': points.map((point) => [point.longitude, point.latitude]).toList(),
        },
      });
    }
    await controller.setGeoJsonSource(sourceId, {
      'type': 'FeatureCollection', 'features': features,
    });
  }

  Future<void> _selectRouteAlternative(int index) async {
    if (_isNavigating || _isBuildingRoute || index < 0 || index >= _routeAlternatives.length) return;
    final option = _routeAlternatives[index];
    final points = option['points'] as List<LatLng>;
    final steps = option['steps'] as List<Map<String, dynamic>>;
    if (points.length < 2) return;
    setState(() {
      _selectedRouteIndex = index;
      _routePoints = points;
      _navigationSteps = steps;
      _navigationStepIndex = steps.length > 1 ? 1 : 0;
      _routeProgressIndex = 0;
      _birdRouteSegmentIndex = 0;
      _navigationBearing = _bearingBetween(points[0], points[1]);
      _routeDistanceKm = (option['distanceMeters'] as num).toDouble() / 1000;
      _routeDurationMinutes = (option['durationSeconds'] as num).toDouble() / 60;
      final snapDistance = (option['endSnapDistanceMeters'] as num?)?.toDouble();
      _destinationRoadPoint = snapDistance != null && snapDistance <= 180.0 ? points.last : null;
    });
    await _drawRouteLine();
    await _fitRoutePreview(points);
  }

  Future<void> _fitRoutePreview(List<LatLng> points) async {
    final controller = _mapController;
    if (controller == null || !_mapLoaded || points.length < 2) return;
    var south = points.first.latitude;
    var north = points.first.latitude;
    var west = points.first.longitude;
    var east = points.first.longitude;
    for (final point in points.skip(1)) {
      south = math.min(south, point.latitude);
      north = math.max(north, point.latitude);
      west = math.min(west, point.longitude);
      east = math.max(east, point.longitude);
    }
    if ((north - south).abs() < 0.00008) { south -= 0.00004; north += 0.00004; }
    if ((east - west).abs() < 0.00008) { west -= 0.00004; east += 0.00004; }
    await _setBirdViewportPadding(false);
    _cameraFollowInProgress = true;
    try {
      await controller.animateCamera(
        CameraUpdate.newLatLngBounds(
          LatLngBounds(
            southwest: LatLng(south, west),
            northeast: LatLng(north, east),
          ),
          left: 28, top: 154, right: 76, bottom: 178,
        ),
        duration: const Duration(milliseconds: 650),
      );
    } finally {
      _cameraFollowInProgress = false;
    }
  }

  Future<void> _drawRouteLine({int? requestId, bool remainingOnly = false}) async {
    final controller = _mapController;
    if (controller == null || !_mapLoaded || _routePoints.length < 2) return;

    const sourceId = 'bake-active-route-source';
    final sourceIds = await controller.getSourceIds();
    if (!sourceIds.contains(sourceId)) {
      await controller.addGeoJsonSource(sourceId, {
        'type': 'FeatureCollection',
        'features': <Map<String, dynamic>>[],
      });
    }

    final layerIds = await controller.getLayerIds();
    final belowLabels = layerIds.contains('road-labels') ? 'road-labels' : null;
    if (!layerIds.contains('bake-active-route-casing')) {
      await controller.addLineLayer(
        sourceId,
        'bake-active-route-casing',
        const LineLayerProperties(
          lineColor: '#075B35',
          lineWidth: 16,
          lineOpacity: 0.98,
          lineCap: 'round',
          lineJoin: 'round',
        ),
        belowLayerId: belowLabels,
        filter: ['==', ['get', 'kind'], 'route'],
      );
    }
    if (!layerIds.contains('bake-active-route-access-casing')) {
      await controller.addLineLayer(
        sourceId,
        'bake-active-route-access-casing',
        const LineLayerProperties(
          lineColor: '#075B35',
          lineWidth: 8,
          lineOpacity: 1,
          lineCap: 'round',
          lineJoin: 'round',
        ),
        belowLayerId: belowLabels,
        filter: ['==', ['get', 'kind'], 'access'],
      );
    }
    if (!layerIds.contains('bake-active-route-core')) {
      await controller.addLineLayer(
        sourceId,
        'bake-active-route-core',
        const LineLayerProperties(
          lineColor: '#28C76F',
          lineWidth: 11,
          lineOpacity: 1,
          lineCap: 'round',
          lineJoin: 'round',
        ),
        belowLayerId: belowLabels,
        filter: ['==', ['get', 'kind'], 'route'],
      );
    }
    if (!layerIds.contains('bake-active-route-access-core')) {
      await controller.addLineLayer(
        sourceId,
        'bake-active-route-access-core',
        const LineLayerProperties(
          lineColor: '#F2C94C',
          lineWidth: 4,
          lineOpacity: 1,
          lineCap: 'round',
          lineJoin: 'round',
        ),
        belowLayerId: belowLabels,
        filter: ['==', ['get', 'kind'], 'access'],
      );
    }

    final routeCoordinates = remainingOnly && _isNavigating
        ? <LatLng>[
            if (_lastMarkerPoint != null) _lastMarkerPoint!,
            ..._routePoints.skip((_birdRouteSegmentIndex + 1).clamp(0, _routePoints.length).toInt()),
          ]
        : _routePoints;
    if (routeCoordinates.length < 2) return;
    final features = <Map<String, dynamic>>[
      {
        'type': 'Feature',
        'properties': {'kind': 'route'},
        'geometry': {
          'type': 'LineString',
          'coordinates': routeCoordinates.map((point) => [
            point.longitude,
            point.latitude,
          ]).toList(),
        },
      },
    ];

    // Keep the existing short dashed access strip and its exact coordinates.
    final roadPoint = _destinationRoadPoint;
    final destination = _selectedPoint;
    if (roadPoint != null && destination != null) {
      final distance = Geolocator.distanceBetween(
        roadPoint.latitude, roadPoint.longitude,
        destination.latitude, destination.longitude,
      );
      if (distance >= 1.5 && distance <= 180.0) {
        const dashMeters = 4.0;
        const periodMeters = 7.0;
        final count = (distance / periodMeters).ceil();
        for (var i = 0; i < count; i++) {
          final fromMeters = i * periodMeters;
          final toMeters = math.min(fromMeters + dashMeters, distance);
          if (toMeters <= fromMeters) continue;
          LatLng at(double meters) {
            final t = (meters / distance).clamp(0.0, 1.0);
            return LatLng(
              roadPoint.latitude + (destination.latitude - roadPoint.latitude) * t,
              roadPoint.longitude + (destination.longitude - roadPoint.longitude) * t,
            );
          }
          final from = at(fromMeters);
          final to = at(toMeters);
          features.add({
            'type': 'Feature',
            'properties': {'kind': 'access'},
            'geometry': {
              'type': 'LineString',
              'coordinates': [
                [from.longitude, from.latitude],
                [to.longitude, to.latitude],
              ],
            },
          });
        }
      }
    }

    if (requestId != null && (requestId != _routeRequestId || _selectedPoint == null)) return;
    await controller.setGeoJsonSource(sourceId, {
      'type': 'FeatureCollection',
      'features': features,
    });
  }

  Future<void> _buildRoute({bool reroute = false}) async {
    final destination = _selectedPoint;
    if (destination == null || _isBuildingRoute) return;
    final requestId = ++_routeRequestId;
    if (_currentPosition == null) await _initializeLocation();
    if (!mounted || requestId != _routeRequestId || _selectedPoint == null) return;
    final origin = _currentPosition;
    if (origin == null) {
      if (!reroute) _showMessage('Для построения маршрута включите GPS.');
      return;
    }
    setState(() {
      _isBuildingRoute = true;
      if (!reroute) {
        _routeDistanceKm = null;
        _routeDurationMinutes = null;
      } else {
        _isRerouting = true;
      }
    });
    try {
      if (!_isGraphReady) {
        final status = await _routerChannel.invokeMapMethod<String, dynamic>('initRouter');
        if (!mounted || requestId != _routeRequestId || _selectedPoint == null) return;
        _isGraphReady = status?['ready'] == true;
      }
      if (!_isGraphReady) {
        _showMessage('Нажмите «Загрузить граф (.bri)» внизу справа');
        return;
      }
      // CompactGraphRouter.buildRoute performs the authoritative road-edge snap
      // and returns that projected road coordinate as the first route point.
      final result = await _routerChannel.invokeMapMethod<String, dynamic>(
        reroute ? 'buildRoute' : 'buildRouteAlternatives',
        {
          'startLat': origin.latitude, 'startLon': origin.longitude,
          'endLat': destination.latitude, 'endLon': destination.longitude,
          'startBearing': origin.heading.isFinite && origin.speed >= 0.8 ? origin.heading : null,
          'startSpeedKmh': (origin.speed * 3.6).clamp(0.0, 250.0),
        },
      );
      if (!mounted || requestId != _routeRequestId || _selectedPoint == null) return;
      if (result == null) throw Exception('Локальный маршрутизатор не вернул маршрут');
      final rawRoutes = reroute ? <dynamic>[result] : (result['routes'] as List<dynamic>? ?? []);
      final alternatives = rawRoutes.map((value) {
        final route = Map<String, dynamic>.from(value as Map);
        final rawPoints = route['points'] as List<dynamic>? ?? [];
        final points = rawPoints.map((value) {
          final pair = value as List<dynamic>;
          return LatLng((pair[0] as num).toDouble(), (pair[1] as num).toDouble());
        }).toList();
        final rawSteps = route['steps'] as List<dynamic>? ?? [];
        final steps = rawSteps.map((value) {
          final step = Map<String, dynamic>.from(value as Map);
          step['instruction'] = (step['instruction'] ?? _maneuverInstruction(step)).toString();
          return step;
        }).toList();
        return <String, dynamic>{
          'points': points, 'steps': steps,
          'distanceMeters': (route['distanceMeters'] as num?) ?? 0,
          'durationSeconds': (route['durationSeconds'] as num?) ?? 0,
          'endSnapDistanceMeters': route['endSnapDistanceMeters'],
        };
      }).where((route) => (route['points'] as List<LatLng>).length >= 2).toList();
      if (alternatives.isEmpty) throw Exception('Маршрут содержит недостаточно точек');
      _routeAlternatives = alternatives;
      _selectedRouteIndex = 0;
      final selectedRoute = alternatives.first;
      final points = selectedRoute['points'] as List<LatLng>;
      final steps = selectedRoute['steps'] as List<Map<String, dynamic>>;
      _routePoints = points;
      _routeProgressIndex = 0;
      _birdRouteSegmentIndex = 0;
      // Preview framing fits the complete selected route into the map area.
      _navigationBearing = _bearingBetween(points.first, points[1]);

      // Use the router's exact snapped start coordinate for the bird too.
      await _updateNavigationMarker(origin, forcedPoint: points.first);
      final snapDistance = (selectedRoute['endSnapDistanceMeters'] as num?)?.toDouble();
      _destinationRoadPoint = snapDistance != null && snapDistance <= 180.0 ? points.last : null;
      _navigationSteps = steps;
      _navigationStepIndex = steps.length > 1 ? 1 : 0;
      _routeProgressIndex = 0;
      await _drawAlternativeRouteLines();
      await _drawRouteLine(requestId: requestId);
      await _fitRoutePreview(points);
      if (!mounted || requestId != _routeRequestId || _selectedPoint == null) return;
      setState(() {
        _routeDistanceKm = (selectedRoute['distanceMeters'] as num).toDouble() / 1000;
        _routeDurationMinutes = (selectedRoute['durationSeconds'] as num).toDouble() / 60;
        _navigationInstruction = steps.length > 1 ? steps[1]['instruction'] as String : 'Продолжайте движение';
        _navigationRoadName = steps.length > 1 ? (steps[1]['name'] as String? ?? '') : '';
        _distanceToNextManeuver = 0;
        if (reroute) _isNavigating = true;
      });
    } catch (error) {
      if (mounted && requestId == _routeRequestId && _selectedPoint != null) {
        await _clearRouteLine();
        if (requestId != _routeRequestId || _selectedPoint == null) return;
        setState(() {
          _routePoints = [];
          _routeAlternatives = [];
          _selectedRouteIndex = 0;
          _navigationSteps = [];
          _routeDistanceKm = null;
          _routeDurationMinutes = null;
          _isNavigating = false;
        });
        _stopBirdMotionFusion();
      }
      if (mounted && requestId == _routeRequestId && !reroute) {
        if (error is PlatformException && error.code == 'GRAPH_NOT_READY') {
          setState(() => _isGraphReady = false);
          _showMessage('Нажмите «Загрузить граф (.bri)» внизу справа');
        } else {
          _showMessage('Не удалось построить маршрут: $error');
        }
      }
    } finally {
      if (mounted && requestId == _routeRequestId) {
        setState(() { _isBuildingRoute = false; _isRerouting = false; });
      }
    }
  }

  Future<void> _startNavigation() async {
    if (_routePoints.length < 2 || _selectedPoint == null) return;
    if (_currentPosition == null) await _initializeLocation();
    if (_currentPosition == null) {
      _showMessage('Для начала поездки включите GPS.');
      return;
    }
    _cameraFollowHoldTimer?.cancel();
    _cameraFollowPaused = false;
    _birdLastFixElapsedMs = 0;
    _birdGpsAnchor = _routePoints.first;
    _birdGpsAnchorElapsedMs = _birdNowMs();
    _birdGpsFixIntervalMs = 1000;
    _birdSpeedMetersPerSecond = 0;
    _birdHeading = _navigationBearing;
    _birdCorrectionLatitude = 0;
    _birdCorrectionLongitude = 0;
    _birdLastCameraUpdateMs = 0;
    _birdLastSourceUpdateMs = 0;
    await _ensureNavigationBirdLayer();
    await _setBirdViewportPadding(true);
    setState(() {
      _isNavigating = true;
      _navigationStepIndex = _navigationSteps.length > 1 ? 1 : 0;
    });
    try { await _routerChannel.invokeMethod('setNavigationScreenOn', true); } catch (_) {}
    await _startBirdMotionFusion();
    await _updateNavigationProgress(_currentPosition!);
    // Lock startup orientation to the first routed road segment. The initial
    // GPS match can select a nearby later segment while the vehicle is parked.
    final routeStart = _routePoints.first;
    final routeBearing = _bearingBetween(routeStart, _routePoints[1]);
    _navigationBearing = routeBearing;
    _birdBearingTo = routeBearing;
    _cameraBearing = routeBearing;
    _birdHeading = routeBearing;
    _lastMarkerPoint = routeStart;
    _acceptBirdGpsFix(_currentPosition!, routeStart);
    // Apply the route-up camera before the first navigation frame, rather than
    // waiting for the periodic camera-follow loop to rotate the map.
    final controller = _mapController;
    if (controller != null && _mapLoaded) {
      _cameraFollowInProgress = true;
      try {
        await controller.animateCamera(
          CameraUpdate.newCameraPosition(CameraPosition(
            target: routeStart, zoom: 17.8, bearing: routeBearing, tilt: 45,
          )),
          duration: const Duration(milliseconds: 180),
        );
      } finally {
        _cameraFollowInProgress = false;
      }
    }
    await _drawUserLocation();
  }

  Future<void> _finishNavigation() async {
    if (!mounted) return;
    setState(() {
      _isNavigating = false;
      _isRerouting = false;
      _navigationInstruction = '';
      _navigationStepIndex = 0;
    });
    _stopBirdFrameLoop();
    _stopBirdMotionFusion();
    _birdGpsAnchor = _lastMarkerPoint;
    final point = _lastMarkerPoint;
    final position = _currentPosition;
    if (point != null && position != null) {
      await _updateNavigationMarker(position, forcedPoint: point);
    }
    try { await _routerChannel.invokeMethod('setNavigationScreenOn', false); } catch (_) {}
  }

  Future<LatLng?> _updateNavigationProgress(Position position) async {
    if (!_isNavigating || _navigationSteps.isEmpty || _routePoints.isEmpty) return null;
    // Use the same projected point for progress and bird animation.
    // Raw GPS must never become the visible vehicle coordinate.
    final routeLockedPoint = _snapPositionToActiveRoute(position);
    _birdRouteSegmentIndex = _routeProgressIndex.clamp(0, _routePoints.length - 2).toInt();
    final nearestDistance = _lastRouteMatchDistanceMeters;
    while (_navigationStepIndex < _navigationSteps.length - 1) {
      final location = _navigationSteps[_navigationStepIndex]['location'] as List<dynamic>;
      final distance = Geolocator.distanceBetween(position.latitude, position.longitude,
        (location[1] as num).toDouble(), (location[0] as num).toDouble());
      if (distance > 28) break;
      _navigationStepIndex++;
    }
    final currentStep = _navigationSteps[_navigationStepIndex];
    final location = currentStep['location'] as List<dynamic>;
    final distance = Geolocator.distanceBetween(position.latitude, position.longitude,
      (location[1] as num).toDouble(), (location[0] as num).toDouble());
    var roadName = (currentStep['name'] as String? ?? '').trim();
    if (roadName.isEmpty && _navigationStepIndex + 1 < _navigationSteps.length) {
      roadName = (_navigationSteps[_navigationStepIndex + 1]['name'] as String? ?? '').trim();
    }
    if (mounted) setState(() {
      _navigationInstruction = currentStep['instruction'] as String? ?? 'Продолжайте движение';
      _navigationRoadName = roadName;
      _distanceToNextManeuver = distance;
    });
    if (nearestDistance > 65 && position.speed > 1.5) {
      final now = DateTime.now();
      final last = _lastRerouteAt;
      if (!_isBuildingRoute && (last == null || now.difference(last).inSeconds >= 20)) {
        _lastRerouteAt = now;
        await _buildRoute(reroute: true);
      }
    }
    return nearestDistance <= 40.0 ? routeLockedPoint : null;
  }

  void _pauseCameraFollowForPointer() {
    _cameraFollowHoldTimer?.cancel();
    if (!_cameraFollowPaused && mounted) {
      setState(() => _cameraFollowPaused = true);
    } else {
      _cameraFollowPaused = true;
    }
  }

  void _releaseCameraFollowPointer() {
    if (_activeMapPointers > 0) _activeMapPointers--;
    if (_activeMapPointers != 0) return;
    _cameraFollowHoldTimer?.cancel();
    _cameraFollowHoldTimer = Timer(const Duration(seconds: 9), () {
      if (mounted) setState(() => _cameraFollowPaused = false);
    });
  }

  Future<void> _followUserCamera(Position position) async {
    if (_isNavigating) return;
    final controller = _mapController;
    if (controller == null || !_mapLoaded || _cameraFollowPaused) return;
    final target = _lastMarkerPoint ?? LatLng(position.latitude, position.longitude);
    _cameraFollowInProgress = true;
    try {
      await controller.animateCamera(CameraUpdate.newCameraPosition(CameraPosition(
        target: target, zoom: _currentZoom, bearing: 0, tilt: 0,
      )), duration: const Duration(milliseconds: 300));
    } finally { _cameraFollowInProgress = false; }
  }

  Future<void> _closeSelectedPoint() async {
    _routeRequestId++;
    _stopBirdFrameLoop();
    await _setBirdViewportPadding(false);
    final controller = _mapController;
    if (controller != null && _mapLoaded) {
      try {
        final ids = await controller.getSourceIds();
        if (ids.contains('bake-navigation-bird-source')) {
          await controller.setGeoJsonSource('bake-navigation-bird-source', {
            'type': 'FeatureCollection', 'features': <Map<String, dynamic>>[],
          });
        }
      } catch (_) {}
    }
    _stopBirdMotionFusion();
    await _clearRouteLine();
    if (mounted) {
      setState(() {
        _selectedPoint = null;
        _selectedAddress = '';
        _routeDistanceKm = null;
        _routeDurationMinutes = null;
        _routePoints = [];
        _routeAlternatives = [];
        _selectedRouteIndex = 0;
        _navigationSteps = [];
        _isNavigating = false;
        _navigationInstruction = '';
        _navigationRoadName = '';
        _navigationStepIndex = 0;
        _routeProgressIndex = 0;
        _isResolvingPoint = false;
        _isBuildingRoute = false;
        _isRerouting = false;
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
    _addressSearchDebounce?.cancel();
    FocusManager.instance.primaryFocus?.unfocus();
    SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
    setState(() {
      _searchController.text = _addressLabel(feature);
      _addressResults = [];
    });
    await _showSelectedPoint(LatLng(latitude, longitude), address: _addressLabel(feature));
  }

  void _onMapCreated(MapLibreMapController controller) {
    _mapController = controller;
  }

  Future<void> _restoreNavigationBirdLayer() async {
    final controller = _mapController;
    if (controller == null || !_mapLoaded || !_isNavigating) return;
    try {
      await _ensureNavigationBirdLayer();
      final point = _birdPositionAt(_birdNowMs()) ?? _lastMarkerPoint;
      if (point == null) return;
      await controller.setGeoJsonSource('bake-navigation-bird-source', {
        'type': 'Feature', 'properties': {'bearing': _birdBearingTo},
        'geometry': {'type': 'Point', 'coordinates': [point.longitude, point.latitude]},
      });
      _lastMarkerPoint = point;
      await _setBirdViewportPadding(true);
      if (!_cameraFollowPaused) await _followBirdCamera(point, _birdBearingTo, _birdSpeedMetersPerSecond);
      _startBirdFrameLoop();
    } catch (error) {
      debugPrint('BAKE MAPS navigation bird restore failed: $error');
      _birdStyleReady = false;
    }
  }

  Future<void> _onStyleLoaded() async {
    _birdStyleReady = false;
    _birdViewportPaddingApplied = false;
    await _registerMapObjectImages();
    if (mounted) {
      setState(() => _mapLoaded = true);
      await _ensureNavigationBirdLayer();
      final position = _currentPosition;
      if (position != null && !_hasCenteredOnLocation && !_isNavigating && _routePoints.length < 2) {
        _hasCenteredOnLocation = true;
        await _mapController?.animateCamera(CameraUpdate.newCameraPosition(
          CameraPosition(target: LatLng(position.latitude, position.longitude), zoom: 15),
        ));
      }
      if (_routePoints.length > 1) await _drawRouteLine();
      if (_isNavigating) {
        await _restoreNavigationBirdLayer();
      } else {
        if (_routePoints.length > 1) {
          await _setBirdViewportPadding(true);
          if (_lastMarkerPoint != null && !_cameraFollowPaused) {
            _cameraFollowInProgress = true;
            try {
              await _mapController?.animateCamera(CameraUpdate.newCameraPosition(CameraPosition(
                target: _lastMarkerPoint!, zoom: 17.0, bearing: _navigationBearing, tilt: 0,
              )));
            } finally { _cameraFollowInProgress = false; }
          }
        }
        await _drawUserLocation();
      }
      unawaited(_initializeOfflineGeocoderStatus());
    }
  }

  Future<void> _registerMapObjectIcon(String name,String glyph,{bool roadSign=false,bool trafficLight=false,bool pedestrianCrossing=false}) async {
    final controller=_mapController;if(controller==null)return;const size=40.0;final recorder=ui.PictureRecorder();final canvas=ui.Canvas(recorder);final bounds=ui.Rect.fromLTWH(2,2,36,36);
    final fill=ui.Paint()..color=roadSign?const ui.Color(0xFFFFFFFF):const ui.Color(0xFF263238);
    if(roadSign){canvas.drawCircle(const ui.Offset(20,20),17,fill);canvas.drawCircle(const ui.Offset(20,20),17,ui.Paint()..color=const ui.Color(0xFFD32F2F)..style=ui.PaintingStyle.stroke..strokeWidth=4);}else{canvas.drawRRect(ui.RRect.fromRectAndRadius(bounds,const ui.Radius.circular(9)),fill);canvas.drawRRect(ui.RRect.fromRectAndRadius(bounds,const ui.Radius.circular(9)),ui.Paint()..color=const ui.Color(0xFFFFFFFF)..style=ui.PaintingStyle.stroke..strokeWidth=2);}
    if(trafficLight){final colors=[const ui.Color(0xFFE53935),const ui.Color(0xFFFFC107),const ui.Color(0xFF43A047)];for(var i=0;i<3;i++){canvas.drawCircle(ui.Offset(20,10+i*10),4.2,ui.Paint()..color=colors[i]);}}else if(pedestrianCrossing){final stripe=ui.Paint()..color=const ui.Color(0xFFFFFFFF);for(var i=0;i<5;i++){canvas.drawRRect(ui.RRect.fromRectAndRadius(ui.Rect.fromLTWH(5+i*6,7,3.5,26),const ui.Radius.circular(1)),stripe);}}else{final p=TextPainter(text:TextSpan(text:glyph,style:TextStyle(color:roadSign?const ui.Color(0xFF212121):const ui.Color(0xFFFFFFFF),fontSize:glyph.length>2?10:16,fontWeight:FontWeight.w900)),textDirection:TextDirection.ltr,textAlign:TextAlign.center)..layout(maxWidth:34);p.paint(canvas,ui.Offset((size-p.width)/2,(size-p.height)/2));}
    final picture=recorder.endRecording();final image=await picture.toImage(40,40);final data=await image.toByteData(format:ui.ImageByteFormat.png);picture.dispose();image.dispose();if(data!=null)await controller.addImage(name,data.buffer.asUint8List());
  }
  Future<void> _registerMapObjectImages() async {
    await _registerNavigationArrow();
    await _registerBusStopImage();await _registerMapObjectIcon('bake_camera','📷');await _registerMapObjectIcon('bake_traffic_light','',trafficLight:true);await _registerMapObjectIcon('bake_pedestrian_crossing','',pedestrianCrossing:true);await _registerMapObjectIcon('bake_speed_bump','≋');
    await _registerMapObjectIcon('bake_sign_stop','STOP',roadSign:true);
    await _registerMapObjectIcon('bake_sign_yield','▼',roadSign:true);
    await _registerMapObjectIcon('bake_sign_no_entry','−',roadSign:true);
    await _registerMapObjectIcon('bake_sign_speed_20','20',roadSign:true);
    await _registerMapObjectIcon('bake_sign_speed_40','40',roadSign:true);
    await _registerMapObjectIcon('bake_sign_speed_60','60',roadSign:true);
    await _registerMapObjectIcon('bake_sign_speed_80','80',roadSign:true);
    await _registerMapObjectIcon('bake_sign_pedestrian','🚸',roadSign:true);
    await _registerMapObjectIcon('bake_sign_no_parking','P̸',roadSign:true);
    await _registerMapObjectIcon('bake_sign_warning','!',roadSign:true);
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
    // Prefer the archive imported by ADMIN. The old local archive remains a fallback.
    try {
      final sharedUrl = await _sharedChannel.invokeMethod<String>('loadPmtilesFromFolder');
      if (sharedUrl != null && sharedUrl.isNotEmpty) {
        await _applyLocalMap(sharedUrl);
        return;
      }
    } catch (_) {
      // Fall back to the previously imported local archive.
    }
    try {
      final directory = await getApplicationDocumentsDirectory();
      final mapFile = File('${directory.path}/BAKE_MAPS/$_mapFileName');
      if (await mapFile.exists() && await mapFile.length() > 0) {
        final localUrl = await _sharedChannel.invokeMethod<String>(
          'startPmtilesFileServer',
          {'path': mapFile.path},
        );
        if (localUrl == null || localUrl.isEmpty) {
          throw const FileSystemException('Не удалось запустить локальный сервер PMTiles.');
        }
        await _applyLocalMap(localUrl);
      }
    } catch (_) {
      // Keep the development map available if neither archive can be read.
    }
  }

  Future<void> _loadGeocoderGeoJson() async {
    if (_geocoderGeoJsonLoaded) return;
    try {
      final raw = await rootBundle.loadString('data/import/osm-neighborhood-labels.geojson');
      final data = jsonDecode(raw) as Map<String, dynamic>;
      _bundledGeocoderFeatures = (data['features'] as List<dynamic>? ?? [])
          .whereType<Map<String, dynamic>>()
          .map((feature) {
            final properties = Map<String, dynamic>.from(feature['properties'] as Map? ?? {});
            properties['source'] = 'OSM GeoJSON';
            return <String, dynamic>{...feature, 'properties': properties};
          }).toList();
    } catch (_) {
      _bundledGeocoderFeatures = [];
    } finally {
      _geocoderGeoJsonLoaded = true;
    }
  }

  Future<void> _loadSharedEdits() async {
    try {
      _hasSharedEditsFolder = await _sharedChannel.invokeMethod<bool>('hasSharedFolder') ?? false;
      if (!_hasSharedEditsFolder) return;
      final raw = await _sharedChannel.invokeMethod<String>('readSharedEdits');
      if (raw == null || raw.isEmpty) {
        _sharedFeatures = [];
      } else {
        final data = jsonDecode(raw) as Map<String, dynamic>;
        _sharedFeatures = (data['features'] as List<dynamic>? ?? [])
            .whereType<Map<String, dynamic>>()
            .toList();
      }
    } catch (_) {
      _hasSharedEditsFolder = false;
    }
  }

  Future<void> _applyLocalMap(String pmtilesUrl) async {
    final styleText = await rootBundle.loadString(
      'assets/styles/bake-maps.json',
    );
    final style = jsonDecode(styleText) as Map<String, dynamic>;
    final styleLayers = style['layers'] as List<dynamic>;
    await _loadSharedEdits();
    final sources = style['sources'] as Map<String, dynamic>;
    final source = sources['bake-kazakhstan'] as Map<String, dynamic>;
    source['url'] = pmtilesUrl;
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
    sources['bake-admin-edits'] = {'type':'geojson','data':{'type':'FeatureCollection','features':_featuresForMap(_sharedFeatures)}};
    styleLayers.addAll([
      {'id':'bake-admin-fill','type':'fill','source':'bake-admin-edits','filter':['==',['geometry-type'],'Polygon'],'paint':{'fill-color':'#e9b83f','fill-opacity':0.28}},
       {'id':'bake-admin-camera-coverage','type':'fill','source':'bake-admin-edits','filter':['==',['get','kind'],'camera_coverage'],'paint':{'fill-color':'#7B1FA2','fill-opacity':0.18,'fill-outline-color':'#7B1FA2'}},
       {'id':'bake-admin-crossing-zebra','type':'fill','source':'bake-admin-edits','filter':['==',['get','kind'],'crossing_zebra'],'paint':{'fill-color':'#FFFFFF','fill-opacity':0.98,'fill-outline-color':'#555555'}},
      {'id':'bake-admin-line','type':'line','source':'bake-admin-edits','filter':['all',['==',['geometry-type'],'LineString'],['!=',['get','kind'],'crossing'],['!=',['get','kind'],'street']],'paint':{'line-color':'#2878B8','line-width':['interpolate',['linear'],['zoom'],10,1.3,13,2.4,16,3.4,19,4.8,22,7]}},
      {'id':'bake-admin-point-marker','type':'circle','source':'bake-admin-edits','filter':['all',['==',['geometry-type'],'Point'],['!=',['get','kind'],'street'],['!=',['get','kind'],'bus_stop'],['!=',['get','kind'],'house_number'],['!=',['get','kind'],'camera'],['!=',['get','kind'],'traffic_light'],['!=',['get','kind'],'road_sign'],['!=',['get','kind'],'speed_bump']],'paint':{'circle-radius':['interpolate',['linear'],['zoom'],10,3,14,5,18,7],'circle-color':['match',['get','kind'],'school','#2E7D32','hospital','#C62828','shop','#EF6C00','crossing','#00838F','parking','#455A64','#F2C94C'],'circle-stroke-color':'#FFFFFF','circle-stroke-width':1.5}},
      {'id':'bake-admin-camera-icon','type':'symbol','source':'bake-admin-edits','minzoom':11,'filter':['all',['==',['geometry-type'],'Point'],['==',['get','kind'],'camera']],'layout':{'icon-image':'bake_camera','icon-size':['interpolate',['linear'],['zoom'],11,0.4,15,0.7,19,0.9],'icon-anchor':'bottom','icon-allow-overlap':false,'icon-ignore-placement':false}},
{'id':'bake-admin-traffic-light-icon','type':'symbol','source':'bake-admin-edits','minzoom':11,'filter':['all',['==',['geometry-type'],'Point'],['==',['get','kind'],'traffic_light']],'layout':{'icon-image':'bake_traffic_light','icon-size':['interpolate',['linear'],['zoom'],11,0.4,15,0.7,19,0.9],'icon-anchor':'bottom','icon-allow-overlap':false,'icon-ignore-placement':false}},
{'id':'bake-admin-speed-bump-icon','type':'symbol','source':'bake-admin-edits','minzoom':12,'filter':['all',['==',['geometry-type'],'Point'],['==',['get','kind'],'speed_bump']],'layout':{'icon-image':'bake_speed_bump','icon-size':['interpolate',['linear'],['zoom'],12,0.4,15,0.7,19,0.9],'icon-anchor':'bottom','icon-allow-overlap':false,'icon-ignore-placement':false}},
{'id':'bake-admin-road-sign-icon','type':'symbol','source':'bake-admin-edits','minzoom':11,'filter':['all',['==',['geometry-type'],'Point'],['==',['get','kind'],'road_sign']],'layout':{'icon-image':['match',['get','sign_code'],'stop','bake_sign_stop','yield','bake_sign_yield','no_entry','bake_sign_no_entry','speed_20','bake_sign_speed_20','speed_40','bake_sign_speed_40','speed_60','bake_sign_speed_60','speed_80','bake_sign_speed_80','pedestrian','bake_sign_pedestrian','no_parking','bake_sign_no_parking','warning','bake_sign_warning','bake_sign_warning'],'icon-size':['interpolate',['linear'],['zoom'],11,0.4,15,0.7,19,0.9],'icon-anchor':'bottom','icon-allow-overlap':false,'icon-ignore-placement':false}},
      {'id':'bake-admin-bus-stop-icon','type':'symbol','source':'bake-admin-edits','minzoom':12,'filter':['all',['==',['geometry-type'],'Point'],['==',['get','kind'],'bus_stop']],'layout':{'icon-image':'bake_bus_stop','icon-size':['interpolate',['linear'],['zoom'],12,1.44,16,1.8,19,2.16],'icon-anchor':'center','icon-allow-overlap':true,'icon-ignore-placement':false}},
      {'id':'bake-admin-bus-stop-label','type':'symbol','source':'bake-admin-edits','minzoom':13,'filter':['all',['==',['geometry-type'],'Point'],['==',['get','kind'],'bus_stop']],'layout':{'text-field':['coalesce',['get','name:ru'],['get','name:kk'],['get','name'],''],'text-font':['Open Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],14.5,10.5,17,14],'text-offset':[0,0.15],'text-anchor':'top','text-max-width':11,'text-allow-overlap':true,'text-ignore-placement':true,'text-optional':true},'paint':{'text-color':'#202020','text-halo-color':'#FFFFFF','text-halo-width':1.6}},
      {'id':'bake-admin-house-number-label','type':'symbol','source':'bake-admin-edits','minzoom':16,'filter':['all',['==',['geometry-type'],'Point'],['==',['get','kind'],'house_number']],'layout':{'text-field':['coalesce',['get','number'],''],'text-font':['Open Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],16,10,18,12,19,13],'text-offset':[0,0.45],'text-anchor':'top','text-max-width':5,'text-allow-overlap':false,'text-ignore-placement':false},'paint':{'text-color':'#202020','text-halo-color':'#FFFFFF','text-halo-width':1.6}},
      {'id':'bake-admin-school-label','type':'symbol','source':'bake-admin-edits','minzoom':13.5,'filter':['all',['==',['geometry-type'],'Point'],['==',['get','kind'],'school']],'layout':{'text-field':['coalesce',['get','name'],''],'text-font':['Open Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],14.5,11,17,14],'text-offset':[0,0.15],'text-anchor':'top','text-max-width':10,'text-allow-overlap':true,'text-ignore-placement':true,'text-optional':true},'paint':{'text-color':'#202020','text-halo-color':'#FFFFFF','text-halo-width':1.6}},
       {'id':'bake-admin-shop-label','type':'symbol','source':'bake-admin-edits','minzoom':10,'filter':['all',['==',['geometry-type'],'Point'],['==',['get','kind'],'shop']],'layout':{'text-field':['coalesce',['get','name'],['get','kind_label'],''],'text-font':['Open Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],10,7,13,9,16,11,19,13],'text-offset':[0,0.15],'text-anchor':'top','text-max-width':10,'text-allow-overlap':true,'text-ignore-placement':true,'text-optional':true},'paint':{'text-color':'#202020','text-halo-color':'#FFFFFF','text-halo-width':1.6}},
      {'id':'bake-admin-point-label','type':'symbol','source':'bake-admin-edits','minzoom':10,'filter':['all',['==',['geometry-type'],'Point'],['!=',['get','kind'],'bus_stop'],['!=',['get','kind'],'house_number'],['!=',['get','kind'],'school'],['!=',['get','kind'],'shop'],['!=',['get','kind'],'camera'],['!=',['get','kind'],'traffic_light'],['!=',['get','kind'],'road_sign'],['!=',['get','kind'],'speed_bump']],'layout':{'text-field':['coalesce',['get','name'],['get','kind_label'],''],'text-font':['Open Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],10,7,13,9,16,11,19,13],'text-offset':[0,1.3],'text-anchor':'top','text-allow-overlap':false},'paint':{'text-color':'#202020','text-halo-color':'#FFFFFF','text-halo-width':1.6}},
      {'id':'bake-admin-line-label','type':'symbol','source':'bake-admin-edits','minzoom':13,'filter':['all',['==',['geometry-type'],'LineString'],['==',['get','kind'],'street']],'layout':{'symbol-placement':'line','text-field':['coalesce',['get','name'],['get','kind_label'],''],'text-font':['Open Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],11,7.5,15,10,17,12.5,19,15,22,18],'text-max-width':10,'text-allow-overlap':false,'text-ignore-placement':false},'paint':{'text-color':'#202020','text-halo-color':'#FFFFFF','text-halo-width':1.6}},
      {'id':'bake-admin-other-line-label','type':'symbol','source':'bake-admin-edits','filter':['all',['==',['geometry-type'],'LineString'],['!=',['get','kind'],'street']],'layout':{'symbol-placement':'line','text-field':['coalesce',['get','name'],['get','kind_label'],''],'text-size':['interpolate',['linear'],['zoom'],10,7,14,9,18,12,20,13],'text-font':['Open Sans Regular'],'text-allow-overlap':false},'paint':{'text-color':'#202020','text-halo-color':'#FFFFFF','text-halo-width':1.6}},
      {'id':'bake-admin-area-label','type':'symbol','source':'bake-admin-edits','minzoom':11,'filter':['all',['==',['geometry-type'],'Polygon'],['==',['get','kind'],'district']],'layout':{'text-field':['coalesce',['get','name'],['get','kind_label'],''],'text-font':['Open Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],11,8,14,10,17,12,20,14],'text-max-width':12,'text-allow-overlap':false,'text-ignore-placement':false,'text-optional':true},'paint':{'text-color':'#202020','text-halo-color':'#FFFFFF','text-halo-width':1.6}},
      {'id':'bake-admin-other-area-label','type':'symbol','source':'bake-admin-edits','filter':['all',['==',['geometry-type'],'Polygon'],['!=',['get','kind'],'district']],'layout':{'text-field':['coalesce',['get','name'],['get','kind_label'],''],'text-size':['interpolate',['linear'],['zoom'],9,7,13,9,17,12,20,13],'text-font':['Open Sans Regular'],'text-allow-overlap':false},'paint':{'text-color':'#202020','text-halo-color':'#FFFFFF','text-halo-width':1.6}}
    ]);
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
        'text-allow-overlap': false,
        'text-ignore-placement': false,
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

  Future<void> _initializeOfflineGeocoderStatus() async {
    String? connectionError;
    try {
      await BakeOfflineGeocoder.instance.initialize();
    } catch (error) {
      connectionError = error.toString();
    }
    final ready = BakeOfflineGeocoder.instance.isReady;
    if (!mounted) return;
    final wasReady = _isOfflineGeocoderReady;
    setState(() => _isOfflineGeocoderReady = ready);
    if (ready && !wasReady) {
      _showMessage('Геокодер подключён');
    } else if (connectionError != null) {
      _showMessage('Ошибка подключения геокодера: ' + connectionError);
    }
  }

  Future<void> _importAddressDatabase() async {
    if (_isImportingAddressDb) return;
    final selected = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['db', 'sqlite', 'gz', 'zip'],
    );
    if (selected.isEmpty) return;
    final path = selected.first.path;
    if (path == null) {
      _showMessage('Не удалось открыть выбранную базу.');
      return;
    }
    setState(() => _isImportingAddressDb = true);
    try {
      final count = await BakeOfflineGeocoder.instance.installDatabaseFromFile(File(path));
      if (mounted) {
        setState(() => _isOfflineGeocoderReady = BakeOfflineGeocoder.instance.isReady);
        _showMessage('Геокодер подключён: ' + count.toString() + ' объектов.');
      }
    } catch (error) {
      if (mounted) _showMessage('Не удалось подключить базу адресов: ' + error.toString());
    } finally {
      if (mounted) setState(() => _isImportingAddressDb = false);
    }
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
      if (await temporaryFile.length() != await source.length()) {
        throw const FileSystemException('Копирование PMTiles завершилось не полностью.');
      }
      final check = await temporaryFile.open();
      final copiedMagic = await check.read(7);
      await check.close();
      if (ascii.decode(copiedMagic, allowInvalid: true) != 'PMTiles') {
        throw const FormatException('Скопированный файл PMTiles повреждён.');
      }
      File? backup;
      if (await destination.exists()) {
        backup = File('${destination.path}.previous');
        if (await backup.exists()) await backup.delete();
        await destination.rename(backup.path);
      }
      File importedFile;
      try {
        importedFile = await temporaryFile.rename(destination.path);
      } catch (_) {
        if (backup != null && await backup.exists()) {
          await backup.rename(destination.path);
        }
        rethrow;
      }
      final localUrl = await _sharedChannel.invokeMethod<String>(
        'startPmtilesFileServer',
        {'path': importedFile.path},
      );
      if (localUrl == null || localUrl.isEmpty) {
        if (backup != null && await backup.exists()) {
          await importedFile.delete();
          await backup.rename(destination.path);
        }
        throw const FileSystemException('Не удалось запустить локальный сервер PMTiles.');
      }
      if (backup != null && await backup.exists()) await backup.delete();
      await _applyLocalMap(localUrl);
      _showMessage('Офлайн-карта Казахстана подключена.');
    } catch (error) {
      _showMessage('Не удалось подключить карту: $error');
    } finally {
      if (mounted) setState(() => _isImporting = false);
    }
  }

  void _toggleTheme() { if (!_hasLocalMap || _dayStyleString == null) { _showMessage('Сначала подключите карту BAKE MAPS.'); return; } if (_isNight) { setState(() { _isNight=false; _styleString=_dayStyleString!; _mapLoaded=false; }); return; } final style=jsonDecode(_styleString) as Map<String,dynamic>; for (final item in style['layers'] as List<dynamic>) { final layer=item as Map<String,dynamic>; final p=layer['paint']; if (p is! Map<String,dynamic>) continue; final id=layer['id']; if (id=='background') p['background-color']='#171B20'; if (id=='landcover'||id=='landuse') p['fill-color']='#293036'; if (id=='water') p['fill-color']='#172E3A'; if (id=='building') p['fill-color']='#343A40'; if (id=='roads-casing') p['line-color']='#343A40'; if (id=='roads') p['line-color']=['match',['get','class'],'motorway','#D69A45','trunk','#D19A50','primary','#C98D43','secondary','#B98142','tertiary','#A87943','minor','#8D765A','service','#77736B','#77736B']; if (id=='water-labels'||id=='road-labels'||id=='place-labels'||id=='house-numbers') { p['text-color']='#F4F1E8'; p['text-halo-color']='#252B30'; } } setState(() { _isNight=true; _styleString=jsonEncode(style); _mapLoaded=false; }); }

  void _clearAddressSearch() {
    _addressSearchDebounce?.cancel();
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

  void _openToolsScreen() {
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (screenContext) => Scaffold(
        appBar: AppBar(title: const Text('Инструменты карты')),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Card(child: ListTile(
              leading: const Icon(Icons.route, color: Color(0xFFF2C94C)),
              title: const Text('Граф дорог'),
              subtitle: Text(_isGraphReady ? 'Граф загружен' : 'Граф ещё не загружен'),
              trailing: _isImportingGraph ? const CircularProgressIndicator() : const Icon(Icons.chevron_right),
              onTap: _isImportingGraph ? null : () async {
                Navigator.of(screenContext).pop();
                await _importGraph();
              },
            )),
            Card(child: ListTile(
              leading: const Icon(Icons.storage, color: Color(0xFFF2C94C)),
              title: const Text('База адресов Bake Geocoder'),
              subtitle: Text(_isImportingAddressDb ? 'Подключение базы…' : _isOfflineGeocoderReady ? 'Геокодер подключён' : 'Геокодер не подключён'),
              trailing: _isImportingAddressDb ? const CircularProgressIndicator() : const Icon(Icons.chevron_right),
              onTap: _isImportingAddressDb ? null : () async {
                Navigator.of(screenContext).pop();
                await _importAddressDatabase();
              },
            )),
            Card(child: ListTile(
              leading: const Icon(Icons.map, color: Color(0xFFF2C94C)),
              title: const Text('Карта Казахстана'),
              subtitle: Text(_hasLocalMap ? 'Карта подключена' : 'Подключить файл карты'),
              trailing: _isImporting ? const CircularProgressIndicator() : const Icon(Icons.chevron_right),
              onTap: _isImporting ? null : () async {
                Navigator.of(screenContext).pop();
                await _importMap();
              },
            )),
            Card(child: ListTile(
              leading: Icon(_isNight ? Icons.light_mode : Icons.dark_mode, color: const Color(0xFFF2C94C)),
              title: Text(_isNight ? 'Дневная тема' : 'Ночная тема'),
              onTap: () { Navigator.of(screenContext).pop(); _toggleTheme(); },
            )),
            Card(child: ListTile(
              leading: const Icon(Icons.public, color: Color(0xFFF2C94C)),
              title: const Text('Показать всю карту'),
              onTap: () { Navigator.of(screenContext).pop(); _resetView(); },
            )),
          ],
        ),
      ),
    ));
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
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_reloadSharedMapAfterResume());
      if (_isNavigating) unawaited(_resumeNavigationAfterAppSwitch());
    }
  }

  Future<void> _resumeNavigationAfterAppSwitch() async {
    // Keep the active route and step index; refresh the GPS fix/stream rather
    // than rebuilding or clearing navigation when returning from another app.
    await _initializeLocation();
    if (!mounted || !_isNavigating) return;
    await _restoreNavigationBirdLayer();
  }

  Future<void> _reloadSharedMapAfterResume() async {
    await _loadSharedEdits();
    if (!_hasLocalMap || !_mapLoaded) return;
    final controller = _mapController;
    if (controller == null) return;
    try {
      await controller.setGeoJsonSource(
        'bake-admin-edits',
        {
          'type': 'FeatureCollection',
          'features': _featuresForMap(_sharedFeatures),
        },
      );
    } catch (_) {
      // Keep the current map visible if the source is temporarily unavailable.
    }
  }

  @override
  void dispose() {
    _cameraFollowHoldTimer?.cancel();
    _stopBirdFrameLoop();
    _stopBirdMotionFusion();
    WidgetsBinding.instance.removeObserver(this);
    _positionSubscription?.cancel();
    _addressSearchDebounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadLocalMapIfPresent();
    unawaited(_loadGeocoderGeoJson());
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // Initialize the offline graph before the first GPS fix is processed.
      await _initializeRouter();
      if (mounted) await _initializeLocation();
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(
        children: [
          Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (_) {
              _activeMapPointers++;
              _pauseCameraFollowForPointer();
            },
            onPointerUp: (_) => _releaseCameraFollowPointer(),
            onPointerCancel: (_) => _releaseCameraFollowPointer(),
            child: MapLibreMap(
            key: ValueKey(_styleString),
            styleString: _styleString,
            initialCameraPosition: const CameraPosition(
              target: LatLng(48.0196, 66.9237),
              zoom: 15.0,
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
            onCameraMove: (position) {
              _currentZoom = position.zoom;
              if (_isPickingDestination) _pendingDestinationPoint = position.target;
            },
            onMapClick: (point, coordinates) => _handleMapTap(coordinates),
            ),
          ),
          if (_isNavigating || _selectedPoint == null)
          Positioned(
            left: 16,
            right: 76,
            top: 12,
            child: SafeArea(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                decoration: BoxDecoration(
                  color: const Color(0xF211151B),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: const Color(0x6650D890)),
                  boxShadow: const [BoxShadow(color: Colors.black38, blurRadius: 12, offset: Offset(0, 4))],
                ),
                child: Row(children: [
                  Icon(
                    _navigationInstruction.toLowerCase().contains('налево') ? Icons.turn_left :
                    _navigationInstruction.toLowerCase().contains('направо') ? Icons.turn_right :
                    _navigationInstruction.toLowerCase().contains('развер') ? Icons.u_turn_left : Icons.straight,
                    color: const Color(0xFF35D879), size: 26,
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _isNavigating ? _navigationInstruction : _routePoints.length > 1 ? 'Маршрут построен' : 'BAKE MAPS',
                        maxLines: 2, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w800),
                      ),
                      if (_isNavigating) ...[
                        if (_navigationRoadName.isNotEmpty)
                          Text(_navigationRoadName,
                            maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Color(0xFFF2C94C), fontSize: 13, fontWeight: FontWeight.w800)),
                        Text('Через ${_formatDistance(_distanceToNextManeuver)}',
                          style: const TextStyle(color: Color(0xFF35D879), fontSize: 14, fontWeight: FontWeight.w700)),
                        Text('Осталось: ${_formatDistance(_remainingRouteMeters())}',
                          style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w600)),
                      ],
                      if (_isRerouting)
                        const Text('Перестраиваем маршрут…', style: TextStyle(color: Color(0xFFF2C94C), fontSize: 12)),
                    ],
                  )),

                ]),
              ),
            ),
          ),
          if (!_isNavigating)
            Positioned(
              left: 16,
              right: 16,
              top: 88,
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
                      onChanged: (value) {
                        setState(() {});
                        _scheduleAddressAutocomplete(value);
                      },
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

          if (_isPickingDestination)
            Positioned.fill(
              child: IgnorePointer(
                child: Center(
                  child: Padding(
                    // Keep the tip of the single pin exactly on the map center.
                    padding: const EdgeInsets.only(bottom: 26),
                    child: Icon(
                      Icons.location_on,
                      color: const Color(0xFFF2C94C),
                      size: 52,
                      shadows: const [Shadow(color: Colors.black54, blurRadius: 8)],
                    ),
                  ),
                ),
              ),
            ),
          if (_isPickingDestination)
            Positioned(
              left: 16, right: 16, bottom: 16,
              child: SafeArea(
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xF211151B),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: const Color(0x99F2C94C)),
                  ),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const Text('Передвиньте карту под меткой и подтвердите точку B',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 8),
                    Row(children: [
                      Expanded(child: OutlinedButton(
                        onPressed: _cancelDestinationPicking,
                        child: const Text('Отмена'),
                      )),
                      const SizedBox(width: 10),
                      Expanded(child: FilledButton.icon(
                        onPressed: _confirmDestinationPicking,
                        icon: const Icon(Icons.check),
                        label: const Text('Подтвердить'),
                        style: FilledButton.styleFrom(backgroundColor: const Color(0xFFF2C94C), foregroundColor: const Color(0xFF11151B)),
                      )),
                    ]),
                  ]),
                ),
              ),
            ),

          if (_selectedPoint != null && !_isPickingDestination)
            Positioned(
              left: 12,
              right: 12,
              bottom: 10,
              child: SafeArea(
                child: Container(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                  decoration: BoxDecoration(
                    color: const Color(0xF211151B),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: const Color(0x99F2C94C)),
                    boxShadow: const [BoxShadow(color: Colors.black45, blurRadius: 16, offset: Offset(0, 4))],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(children: [
                        const Icon(Icons.location_on, color: Color(0xFFF2C94C), size: 20),
                        const SizedBox(width: 7),
                        Expanded(child: Text(_selectedAddress, maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 13))),
                        Text(_isResolvingPoint ? '…' : _routeSummary(),
                          style: const TextStyle(color: Color(0xFFF2C94C), fontSize: 12, fontWeight: FontWeight.w800)),
                        IconButton(
                          constraints: const BoxConstraints.tightFor(width: 32, height: 32),
                          padding: EdgeInsets.zero,
                          onPressed: _closeSelectedPoint,
                          icon: const Icon(Icons.close, color: Colors.white70, size: 19),
                        ),
                      ]),
                      if (!_isNavigating && _routeAlternatives.length > 1) ...[
                        const SizedBox(height: 3),
                        SizedBox(
                          height: 42,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            padding: EdgeInsets.zero,
                            itemCount: _routeAlternatives.length,
                            separatorBuilder: (_, _) => const SizedBox(width: 7),
                            itemBuilder: (context, index) {
                              final option = _routeAlternatives[index];
                              final km = ((option['distanceMeters'] as num).toDouble() / 1000).toStringAsFixed(1);
                              final minutes = ((option['durationSeconds'] as num).toDouble() / 60).round();
                              final selected = index == _selectedRouteIndex;
                              return ChoiceChip(
                                selected: selected,
                                label: Text('${index + 1} · $km км · $minutes мин'),
                                onSelected: _isBuildingRoute ? null : (_) => _selectRouteAlternative(index),
                                selectedColor: const Color(0xFF28C76F),
                                backgroundColor: const Color(0xFF303844),
                                labelStyle: TextStyle(
                                  color: selected ? const Color(0xFF11151B) : Colors.white,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w800,
                                ),
                                visualDensity: VisualDensity.compact,
                                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                side: BorderSide(color: selected ? const Color(0xFF28C76F) : Colors.white24),
                              );
                            },
                          ),
                        ),
                      ],
                      if (_isNavigating && _isRerouting)
                        const Align(
                          alignment: Alignment.centerLeft,
                          child: Text('Перестраиваем маршрут…',
                            style: TextStyle(color: Color(0xFFF2C94C), fontSize: 11)),
                        ),
                      const SizedBox(height: 5),
                      Row(children: [
                        if (!_isNavigating) ...[
                          Expanded(
                            flex: 4,
                            child: OutlinedButton.icon(
                              onPressed: _isBuildingRoute ? null : _startDestinationPicking,
                              icon: const Icon(Icons.open_with, size: 17),
                              label: const Text('Точка B', maxLines: 1),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: const Color(0xFFF2C94C),
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
                                side: const BorderSide(color: Colors.white54),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                        ],
                        Expanded(
                          flex: 6,
                          child: FilledButton.icon(
                            onPressed: _isBuildingRoute
                                ? null
                                : _isNavigating
                                    ? _finishNavigation
                                    : _routePoints.length > 1
                                        ? _startNavigation
                                        : _buildRoute,
                            style: FilledButton.styleFrom(
                              backgroundColor: _isNavigating ? const Color(0xFFCE3B3B) : const Color(0xFFF2C94C),
                              foregroundColor: _isNavigating ? Colors.white : const Color(0xFF11151B),
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
                            ),
                            icon: _isBuildingRoute
                                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                                : Icon(_isNavigating ? Icons.stop : _routePoints.length > 1 ? Icons.play_arrow : Icons.directions, size: 18),
                            label: Text(
                              _isBuildingRoute
                                  ? (_isRerouting ? 'Перестраиваем…' : 'Строим…')
                                  : _isNavigating
                                      ? 'Завершить'
                                      : _routePoints.length > 1
                                          ? 'Начать поездку'
                                          : 'Построить маршрут',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
                            ),
                          ),
                        ),
                      ]),
                    ],
                  ),
                ),
              ),
            ),
          Positioned(
            right: 10,
            top: 150,
            child: SafeArea(child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _MapControl(icon: Icons.add, onPressed: _zoomIn),
                const SizedBox(height: 7),
                _MapControl(icon: Icons.remove, onPressed: _zoomOut),
                const SizedBox(height: 7),
                _MapControl(icon: Icons.my_location, onPressed: _goToMyLocation),
                const SizedBox(height: 7),
                _MapControl(icon: Icons.menu, onPressed: _openToolsScreen),
              ],
            )),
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