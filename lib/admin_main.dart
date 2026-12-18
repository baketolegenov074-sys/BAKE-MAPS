import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';


void main() { WidgetsFlutterBinding.ensureInitialized(); runApp(const AdminApp()); }

class AdminApp extends StatelessWidget {
  const AdminApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'BAKE MAPS ADMIN', debugShowCheckedModeBanner: false,
    theme: ThemeData(brightness: Brightness.dark, scaffoldBackgroundColor: const Color(0xFF101216),
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFFF2C94C), brightness: Brightness.dark), useMaterial3: true),
    home: const AdminScreen(),
  );
}

class AdminScreen extends StatefulWidget {
  const AdminScreen({super.key});
  @override
  State<AdminScreen> createState() => _AdminScreenState();
}

class _AdminScreenState extends State<AdminScreen> {
  String? _style, _error;
  bool _busy = false;
  bool _mapLoaded = false;
  static const String _mapFileName = 'kazakhstan.pmtiles';
  LatLng? _point;
  final List<Map<String, dynamic>> _features = [];

  @override
  void initState() { super.initState(); _readChanges(); _loadLocalMapIfPresent(); }

  Future<void> _readChanges() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final file = File('${dir.path}/BAKE_MAPS_ADMIN/changes.geojson');
      if (await file.exists()) {
        final json = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        final list = json['features'];
        if (list is List) _features.addAll(list.whereType<Map>().map((e) => Map<String, dynamic>.from(e)));
      }
      if (mounted) setState(() {});
    } catch (e) { if (mounted) setState(() => _error = 'Ошибка чтения правок: $e'); }
  }

  Future<void> _loadLocalMapIfPresent() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final file = File('${dir.path}/BAKE_MAPS/$_mapFileName');
      if (await file.exists() && await file.length() > 0) {
        await _applyLocalMap(file);
      }
    } catch (e) {
      if (mounted) setState(() => _error = 'Ошибка открытия сохранённой карты: $e');
    }
  }

  Future<void> _applyLocalMap(File mapFile) async {
    final style = jsonDecode(await rootBundle.loadString('assets/styles/bake-maps.json'))
        as Map<String, dynamic>;
    final sources = style['sources'] as Map<String, dynamic>;
    (sources['bake-kazakhstan'] as Map<String, dynamic>)['url'] =
        'pmtiles://${Uri.file(mapFile.path)}';
    if (!mounted) return;
    setState(() {
      _style = jsonEncode(style);
      _point = null;
      _mapLoaded = false;
      _error = null;
    });
  }

  Future<void> _openMap() async {
    if (_busy) return;
    final selected = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['pmtiles'],
    );
    if (selected == null || selected.files.isEmpty) return;
    final path = selected.files.first.path;
    if (path == null) {
      setState(() => _error = 'Не удалось получить доступ к выбранному файлу.');
      return;
    }

    setState(() { _busy = true; _error = null; });
    try {
      final source = File(path);
      if (!await source.exists()) throw const FileSystemException('Файл не найден.');
      final handle = await source.open();
      final magic = await handle.read(7);
      await handle.close();
      if (ascii.decode(magic, allowInvalid: true) != 'PMTiles') {
        throw const FormatException('Выбран не PMTiles. Сначала распакуйте ZIP.');
      }

      final dir = await getApplicationDocumentsDirectory();
      final folder = Directory('${dir.path}/BAKE_MAPS');
      await folder.create(recursive: true);
      final destination = File('${folder.path}/$_mapFileName');
      final temporary = File('${destination.path}.part');
      if (await temporary.exists()) await temporary.delete();
      await source.openRead().pipe(temporary.openWrite());
      if (await destination.exists()) await destination.delete();
      final imported = await temporary.rename(destination.path);
      await _applyLocalMap(imported);
    } catch (e) {
      if (mounted) setState(() => _error = 'Не удалось подключить PMTiles: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _tap(Point<double> _, LatLng coordinate) => setState(() => _point = coordinate);

  Future<void> _savePoint() async {
    final point = _point;
    if (point == null) return;
    final input = TextEditingController();
    final name = await showDialog<String>(context: context, builder: (context) => AlertDialog(
      title: const Text('Новый объект BAKE'),
      content: TextField(controller: input, autofocus: true, decoration: const InputDecoration(labelText: 'Название')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Отмена')),
        FilledButton(onPressed: () => Navigator.pop(context, input.text.trim()), child: const Text('Сохранить')),
      ],
    ));
    input.dispose();
    if (name == null || name.isEmpty) return;
    _features.add({
      'type': 'Feature',
      'properties': {'name': name, 'source': 'BAKE ADMIN', 'created_at': DateTime.now().toUtc().toIso8601String()},
      'geometry': {'type': 'Point', 'coordinates': [point.longitude, point.latitude]},
    });
    await _persist();
    if (mounted) setState(() {});
  }

  Future<void> _persist() async {
    final dir = await getApplicationDocumentsDirectory();
    final folder = Directory('${dir.path}/BAKE_MAPS_ADMIN');
    await folder.create(recursive: true);
    await File('${folder.path}/changes.geojson').writeAsString(
      jsonEncode({'type': 'FeatureCollection', 'features': _features}), flush: true);
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Правка сохранена локально')));
  }

  Future<void> _undo() async {
    if (_features.isEmpty) return;
    _features.removeLast(); await _persist(); if (mounted) setState(() {});
  }

  @override
  void dispose() { super.dispose(); }

  @override
  Widget build(BuildContext context) => Scaffold(body: Stack(children: [
    if (_style != null) MapLibreMap(
      key: ValueKey(_style), styleString: _style!,
      initialCameraPosition: const CameraPosition(target: LatLng(48.0196, 66.9237), zoom: 4.1),
      minMaxZoomPreference: const MinMaxZoomPreference(2, 20), compassEnabled: true,
      attributionEnabled: true, onMapClick: _tap,
      onStyleLoadedCallback: () { if (mounted) setState(() => _mapLoaded = true); },
    ) else const Center(child: Text('Откройте файл карты Казахстана PMTiles')),
    SafeArea(child: Padding(padding: const EdgeInsets.all(12), child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const Expanded(child: Text('BAKE MAPS ADMIN', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w900))),
          IconButton(onPressed: _busy ? null : _openMap, icon: _busy
            ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))
            : const Icon(Icons.folder_open), tooltip: 'Выбрать PMTiles'),
          IconButton(onPressed: _features.isEmpty ? null : _undo, icon: const Icon(Icons.undo), tooltip: 'Отменить последнюю правку'),
        ]),
        if (_error != null) Material(color: Colors.red.withValues(alpha: .15), child: Padding(padding: const EdgeInsets.all(8), child: Text(_error!))),
        if (_point != null) Card(child: Padding(padding: const EdgeInsets.all(10), child: Column(
          crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Выбранная точка'), Text('${_point!.latitude.toStringAsFixed(6)}, ${_point!.longitude.toStringAsFixed(6)}'),
            const SizedBox(height: 8), FilledButton.icon(onPressed: _savePoint, icon: const Icon(Icons.add_location_alt), label: const Text('Добавить объект BAKE')),
          ],
        ))),
      ],
    ))),
    if (_style != null && !_mapLoaded && _error == null)
      const Center(child: CircularProgressIndicator()),
  ]));
}
