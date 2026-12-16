import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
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
  bool _isLoadingBanks = false;
  final Map<String, Map<String, String>> _bankDetailsByCircleId = {};

  Future<void> _searchAddress() async {
    final query = _searchController.text.trim();
    if (query.length < 3 || _isSearchingAddress) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _isSearchingAddress = true;
      _addressResults = [];
    });
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
    try {
      final uri = Uri.https('photon.komoot.io', '/api/', {
        'q': query,
        // Kazakhstan bounds: [west, south, east, north].
        'bbox': '46.4,40.5,87.3,55.5',
        'limit': '30',
      });
      final request = await client.getUrl(uri);
      request.headers.set(HttpHeaders.userAgentHeader, 'BAKE-MAPS/0.1 (address search)');
      request.headers.set(HttpHeaders.acceptLanguageHeader, 'ru,en;q=0.8');
      final response = await request.close().timeout(const Duration(seconds: 15));
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException('Сервис поиска: HTTP ${response.statusCode}: ${body.substring(0, body.length > 240 ? 240 : body.length)}');
      }
      final decoded = jsonDecode(body) as Map<String, dynamic>;
      final features = decoded['features'] as List<dynamic>? ?? [];
      final results = features.whereType<Map<String, dynamic>>().where((feature) {
        final properties = feature['properties'];
        final countryCode = properties is Map
            ? properties['countrycode']?.toString().toUpperCase()
            : null;
        final geometry = feature['geometry'];
        final coordinates = geometry is Map ? geometry['coordinates'] : null;
        return countryCode == 'KZ' &&
            coordinates is List && coordinates.length >= 2 &&
            coordinates[0] is num && coordinates[1] is num;
      }).take(8).toList();
      if (!mounted) return;
      setState(() => _addressResults = results);
      if (results.isEmpty) _showMessage('Адрес не найден. Уточните улицу и номер дома.');
    } catch (error) {
      if (mounted) _showMessage('Поиск адреса недоступен: $error');
    } finally {
      client.close(force: true);
      if (mounted) setState(() => _isSearchingAddress = false);
    }
  }

  Future<void> _loadBankBranches() async {
    final controller = _mapController;
    if (controller == null || !_mapLoaded || _isLoadingBanks) return;

    setState(() => _isLoadingBanks = true);
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
    try {
      final bounds = await controller.getVisibleRegion();
      final south = bounds.southwest.latitude;
      final west = bounds.southwest.longitude;
      final north = bounds.northeast.latitude;
      final east = bounds.northeast.longitude;
      if ((north - south) > 8 || (east - west) > 8) {
        _showMessage('Приблизьте карту до города, чтобы загрузить отделения банков.');
        return;
      }

      final query = '[out:json][timeout:25];('
          'node["amenity"="bank"]($south,$west,$north,$east);'
          'way["amenity"="bank"]($south,$west,$north,$east);'
          'relation["amenity"="bank"]($south,$west,$north,$east);'
          ');out center tags;';
      final request = await client.postUrl(
        Uri.parse('https://overpass-api.de/api/interpreter'),
      );
      request.headers.contentType = ContentType(
        'application',
        'x-www-form-urlencoded',
        charset: 'utf-8',
      );
      request.headers.set(HttpHeaders.userAgentHeader, 'BAKE-MAPS/0.1 (bank branches map)');
      request.write('data=${Uri.encodeQueryComponent(query)}');
      final response = await request.close().timeout(const Duration(seconds: 30));
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException('Сервис отделений: HTTP ${response.statusCode}');
      }

      final decoded = jsonDecode(body) as Map<String, dynamic>;
      final elements = decoded['elements'] as List<dynamic>? ?? [];
      final options = <CircleOptions>[];
      final details = <Map<String, String>>[];
      final seen = <String>{};
      for (final raw in elements) {
        if (raw is! Map<String, dynamic>) continue;
        final tags = raw['tags'] as Map<String, dynamic>? ?? {};
        final name = (tags['name'] ?? tags['brand'] ?? tags['operator'] ?? 'Банк')
            .toString().trim();
        final latValue = raw['lat'] ?? (raw['center'] as Map?)?['lat'];
        final lonValue = raw['lon'] ?? (raw['center'] as Map?)?['lon'];
        if (latValue is! num || lonValue is! num) continue;
        final latitude = latValue.toDouble();
        final longitude = lonValue.toDouble();
        if (latitude < 40.5 || latitude > 55.5 ||
            longitude < 46.4 || longitude > 87.3) continue;
        final id = '${raw['type']}/${raw['id']}';
        if (!seen.add(id)) continue;

        final street = tags['addr:street']?.toString().trim();
        final house = tags['addr:housenumber']?.toString().trim();
        final city = (tags['addr:city'] ?? tags['addr:place'])?.toString().trim();
        final fullAddress = tags['addr:full']?.toString().trim();
        final addressParts = <String>[
          if (street != null && street.isNotEmpty) street,
          if (house != null && house.isNotEmpty) house,
          if (city != null && city.isNotEmpty) city,
        ];
        final address = fullAddress != null && fullAddress.isNotEmpty
            ? fullAddress
            : addressParts.join(', ');
        options.add(CircleOptions(
          geometry: LatLng(latitude, longitude),
          circleRadius: 8,
          circleColor: '#F2C94C',
          circleStrokeColor: '#11151B',
          circleStrokeWidth: 2.5,
        ));
        details.add({
          'name': name,
          'address': address,
          'coordinates': '${latitude.toStringAsFixed(6)}, ${longitude.toStringAsFixed(6)}',
          'source': 'OpenStreetMap',
        });
      }

      await controller.clearCircles();
      _bankDetailsByCircleId.clear();
      if (options.isNotEmpty) {
        final circles = await controller.addCircles(
          options,
          details.map((item) => Map<String, dynamic>.from(item)).toList(),
        );
        for (var i = 0; i < circles.length; i++) {
          _bankDetailsByCircleId[circles[i].id] = details[i];
        }
      }
      if (mounted) {
        _showMessage(options.isEmpty
            ? 'В этой области отделения банков не найдены в OpenStreetMap.'
            : 'На карте отмечено отделений: ${options.length}. Нажмите на метку для адреса.');
      }
    } catch (error) {
      if (mounted) _showMessage('Не удалось загрузить отделения банков: $error');
    } finally {
      client.close(force: true);
      if (mounted) setState(() => _isLoadingBanks = false);
    }
  }

  void _onBankCircleTapped(Circle circle) {
    final details = _bankDetailsByCircleId[circle.id] ?? circle.data?.map(
      (key, value) => MapEntry(key, value.toString()),
    );
    if (details == null) return;
    final address = details['address']?.trim() ?? '';
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(details['name'] ?? 'Отделение банка'),
        content: Text(
          '${address.isEmpty ? 'Точный адрес не указан в OpenStreetMap.' : address}'
          '\\nКоординаты: ${details['coordinates'] ?? '—'}'
          '\\nИсточник: OpenStreetMap',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Закрыть'),
          ),
        ],
      ),
    );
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

  Future<void> _selectAddress(Map<String, dynamic> feature) async {
    final coordinates = (feature['geometry'] as Map<String, dynamic>)['coordinates'] as List<dynamic>;
    final longitude = (coordinates[0] as num).toDouble();
    final latitude = (coordinates[1] as num).toDouble();
    await _mapController?.animateCamera(
      CameraUpdate.newCameraPosition(
        CameraPosition(target: LatLng(latitude, longitude), zoom: 18),
      ),
    );
    if (!mounted) return;
    setState(() {
      _searchController.text = _addressLabel(feature);
      _addressResults = [];
    });
  }

  void _onMapCreated(MapLibreMapController controller) {
    _mapController = controller;
    controller.onCircleTapped.add(_onBankCircleTapped);
  }

  Future<void> _onStyleLoaded() async {
    await _registerBusStopImage();
    if (mounted) {
      setState(() => _mapLoaded = true);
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
    _searchController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _loadLocalMapIfPresent();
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
                      style: const TextStyle(color: Colors.white),
                      decoration: InputDecoration(
                        hintText: 'Адрес, микрорайон, дом',
                        hintStyle: const TextStyle(color: Colors.white60),
                        prefixIcon: const Icon(Icons.search, color: Color(0xFFF2C94C)),
                        suffixIcon: IconButton(
                          tooltip: 'Найти адрес',
                          onPressed: _isSearchingAddress ? null : _searchAddress,
                          icon: _isSearchingAddress
                              ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                              : const Icon(Icons.arrow_forward, color: Color(0xFFF2C94C)),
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
                  Align(
                    alignment: Alignment.centerRight,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: FilledButton.tonalIcon(
                        onPressed: _isLoadingBanks ? null : _loadBankBranches,
                        icon: _isLoadingBanks
                            ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                            : const Icon(Icons.account_balance),
                        label: Text(_isLoadingBanks ? 'Загрузка отделений…' : 'Отделения банков на карте'),
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xEE11151B),
                          foregroundColor: const Color(0xFFF2C94C),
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
