import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:sqlite3_flutter_libs/sqlite3_flutter_libs.dart';

class BakeOfflineGeocoder {
  BakeOfflineGeocoder._();
  static final instance = BakeOfflineGeocoder._();
  static const _cell = 0.001;
  static const _sharedChannel = MethodChannel('com.bakemaps.admin/pmtiles');
  sqlite.Database? _db;
  SendPort? _workerPort;
  Future<void>? _initializing;
  bool get isReady => _workerPort != null;

  Future<void> initialize() async {
    if (_workerPort != null || _db != null) return;
    final pending = _initializing;
    if (pending != null) return pending;
    final task = _initializeWorker();
    _initializing = task;
    try {
      await task;
    } finally {
      if (identical(_initializing, task)) _initializing = null;
    }
  }

  Future<void> _initializeWorker([String? preferredPath]) async {
    await applyWorkaroundToOpenSqlite3OnOldAndroidVersions();
    String? databasePath = preferredPath;
    if (databasePath == null) {
      try {
        final sharedPath = await _sharedChannel.invokeMethod<String>('copySharedAddressDbToCache');
        if (sharedPath != null) {
          final sharedFile = File(sharedPath);
          if (await sharedFile.exists() && await sharedFile.length() > 100) {
            databasePath = sharedFile.path;
          }
        }
      } catch (_) {
        // Fall back to the private imported database.
      }
    }
    if (databasePath == null) {
      final docs = await getApplicationDocumentsDirectory();
      final file = File(p.join(docs.path, 'BAKE_MAPS', 'addresses.db'));
      if (await file.exists() && await file.length() > 0) databasePath = file.path;
    }
    if (databasePath == null) {
      databasePath = await _downloadDatabaseIfAvailable();
    }
    if (databasePath == null) return;

    final ready = ReceivePort();
    await Isolate.spawn<List<Object?>>(
      _databaseWorker,
      [databasePath, ready.sendPort],
      errorsAreFatal: true,
    );
    final response = await ready.first;
    ready.close();
    if (response is SendPort) _workerPort = response;
    else if (response is String) throw StateError(response);
  }

  Future<String?> _downloadDatabaseIfAvailable() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docs.path, 'BAKE_MAPS'));
    await dir.create(recursive: true);
    final target = File(p.join(dir.path, 'addresses.db'));
    final part = File(target.path + '.download');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    try {
      final uri = Uri.parse(
        'https://github.com/baketolegenov074-sys/BAKE-MAPS/releases/download/'
        'bake-addresses-db-latest/addresses.db.gz',
      );
      final request = await client.getUrl(uri).timeout(const Duration(seconds: 25));
      request.headers.set(HttpHeaders.userAgentHeader, 'BAKE-MAPS/0.2 (offline address database)');
      final response = await request.close().timeout(const Duration(seconds: 30));
      if (response.statusCode != HttpStatus.ok) return null;
      if (response.contentLength > 0 && response.contentLength > 512 * 1024 * 1024) {
        return null;
      }
      if (await part.exists()) await part.delete();
      await GZipCodec().decoder.bind(response)
          .timeout(const Duration(minutes: 10))
          .pipe(part.openWrite());
      final count = await Isolate.run(() => _validateDatabaseFile(part.path));
      if (count <= 0) throw const FormatException('Пустая база адресов.');
      if (await target.exists()) await target.delete();
      await part.rename(target.path);
      return target.path;
    } catch (_) {
      if (await part.exists()) await part.delete();
      return null;
    } finally {
      client.close(force: true);
    }
  }

  static void _databaseWorker(List<Object?> args) {
    final path = args[0] as String;
    final mainPort = args[1] as SendPort;
    final commands = ReceivePort();
    try {
      BakeOfflineGeocoder.instance._open(path);
      mainPort.send(commands.sendPort);
      commands.listen((message) async {
        final values = message as List<Object?>;
        final method = values[0] as String;
        final payload = values[1] as Map<String, dynamic>;
        final reply = values[2] as SendPort;
        try {
          if (method == 'search') {
            final result = await BakeOfflineGeocoder.instance.search(
              payload['query'] as String,
              userLat: payload['userLat'] as double?,
              userLon: payload['userLon'] as double?,
              limit: payload['limit'] as int,
            );
            reply.send(result);
          } else if (method == 'reverse') {
            reply.send(await BakeOfflineGeocoder.instance.reverseGeocode(
              payload['lat'] as double, payload['lon'] as double,
            ));
          } else if (method == 'close') {
            BakeOfflineGeocoder.instance._db?.dispose();
            BakeOfflineGeocoder.instance._db = null;
            reply.send(true);
            commands.close();
          }
        } catch (error) {
          reply.send({'__error': error.toString()});
        }
      });
    } catch (error) {
      mainPort.send(error.toString());
      commands.close();
    }
  }

  Future<dynamic> _request(String method, Map<String, dynamic> payload) async {
    final worker = _workerPort;
    if (worker == null) return null;
    final reply = ReceivePort();
    worker.send([method, payload, reply.sendPort]);
    final result = await reply.first;
    reply.close();
    if (result is Map && result['__error'] != null) {
      throw StateError(result['__error'].toString());
    }
    return result;
  }

  Future<int> installDatabaseFromFile(File source) async {
    if (!await source.exists() || await source.length() < 100) {
      throw const FileSystemException('Файл addresses.db пустой или не найден.');
    }
    await applyWorkaroundToOpenSqlite3OnOldAndroidVersions();
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docs.path, 'BAKE_MAPS'));
    await dir.create(recursive: true);
    final target = File(p.join(dir.path, 'addresses.db'));
    final part = File(target.path + '.part');
    final backup = File(target.path + '.previous');
    if (await part.exists()) await part.delete();
    await source.openRead().pipe(part.openWrite());

    try {
      final validationPath = part.path;
      final count = await Isolate.run(() => _validateDatabaseFile(validationPath));
      await close();
      if (await backup.exists()) await backup.delete();
      if (await target.exists()) await target.rename(backup.path);
      try {
        await part.rename(target.path);
      } catch (_) {
        if (await backup.exists()) await backup.rename(target.path);
        rethrow;
      }
      try {
        await _initializeWorker(target.path);
        if (!isReady) throw const FormatException('Не удалось открыть базу Bake Geocoder.');
      } catch (_) {
        if (await target.exists()) await target.delete();
        if (await backup.exists()) await backup.rename(target.path);
        rethrow;
      }
      if (await backup.exists()) await backup.delete();
      return count;
    } catch (_) {
      if (await part.exists()) await part.delete();
      rethrow;
    }
  }

  void _open(String path) {
    final db = sqlite.sqlite3.open(path, mode: sqlite.OpenMode.readOnly);
    final rows = db.select(
      "SELECT name FROM sqlite_master WHERE type='table' AND name IN ('places','place_tokens','place_grid')",
    );
    final names = rows.map((row) => row['name']).toSet();
    if (!names.contains('places') || !names.contains('place_tokens') || !names.contains('place_grid')) {
      db.dispose();
      throw const FormatException('Не найдена полная схема Bake Geocoder.');
    }
    _db = db;
  }

  static String normalize(String value) {
    var s = value.toLowerCase().replaceAll('ё','е')
      .replaceAll('ә','а').replaceAll('ғ','г').replaceAll('қ','к')
      .replaceAll('ң','н').replaceAll('ө','о').replaceAll('ұ','у')
      .replaceAll('ү','у').replaceAll('һ','х').replaceAll('і','и')
      .replaceAll('ж/м',' жилой массив ');
    s = s.replaceAll(RegExp(r'[^0-9a-zа-я]+'), ' ');
    const aliases = {
      'ул':'улица','улица':'улица','көше':'улица','көшесі':'улица','кошеси':'улица',
      'пр':'проспект','просп':'проспект','проспект':'проспект','дангылы':'проспект','даңғылы':'проспект',
      'мкр':'микрорайон','мкрн':'микрорайон','микрорайон':'микрорайон','шағын':'микрорайон',
      'жм':'жилой массив','жилмассив':'жилой массив',
    };
    return s.split(RegExp(r'\s+')).where((w)=>w.isNotEmpty && w!='дом' && w!='д').map((w)=>aliases[w]??w).join(' ');
  }

  Future<List<Map<String,dynamic>>> search(String query,{double? userLat,double? userLon,int limit=60}) async {
    await initialize();
    if (_workerPort != null) {
      final result = await _request('search', {
        'query': query, 'userLat': userLat, 'userLon': userLon, 'limit': limit,
      });
      return (result as List?)?.cast<Map<String, dynamic>>() ?? [];
    }
    final db=_db; if(db==null)return [];
    final normalized=normalize(query);
    final tokens=normalized.split(' ').where((v)=>v.isNotEmpty).toList();
    if(tokens.isEmpty)return [];
    List<Map<String,Object?>> rows=[];
    try {
      final match=tokens.map((t)=>'"$t"*').join(' AND ');
      rows=db.select('SELECT p.* FROM places_fts JOIN places p ON p.id=places_fts.rowid WHERE places_fts MATCH ? ORDER BY p.priority DESC LIMIT ?',
        [match,limit*3]).map((row)=>Map<String,Object?>.from(row)).toList();
    } catch (_) {
      // The B-tree token table remains available if the FTS module is absent.
      final conditions=<String>[]; final args=<Object?>[];
      for(final token in tokens) {
        conditions.add('EXISTS (SELECT 1 FROM place_tokens t WHERE t.place_id=p.id AND t.token >= ? AND t.token < ?)');
        args..add(token)..add(token+'\uffff');
      }
      args.add(limit*3);
      rows=db.select('SELECT p.* FROM places p WHERE '+conditions.join(' AND ')+' ORDER BY p.priority DESC LIMIT ?',args)
        .map((row)=>Map<String,Object?>.from(row)).toList();
    }
    final result=rows.map(_feature).toList();
    result.sort((a,b) {
      final ap=a['properties'] as Map<String,dynamic>, bp=b['properties'] as Map<String,dynamic>;
      final ae=normalize((ap['display_title']??ap['name']??'').toString())==normalized;
      final be=normalize((bp['display_title']??bp['name']??'').toString())==normalized;
      if(ae!=be)return ae?-1:1;
      final pri=((bp['priority'] as num?)?.toInt()??0).compareTo((ap['priority'] as num?)?.toInt()??0);
      if(pri!=0)return pri;
      return _distance(a,userLat,userLon).compareTo(_distance(b,userLat,userLon));
    });
    final seen = <String>{};
    final unique = <Map<String,dynamic>>[];
    for (final feature in result) {
      final properties = feature['properties'] as Map<String,dynamic>;
      final key = [
        properties['kind'], properties['display_title'], properties['city'],
        properties['district'], properties['housenumber'],
      ].join('|').toLowerCase();
      if (seen.add(key)) unique.add(feature);
      if (unique.length >= limit) break;
    }
    return unique;
  }

  Future<Map<String,dynamic>?> reverseGeocode(double lat,double lon) async {
    await initialize();
    if (_workerPort != null) {
      return await _request('reverse', {'lat': lat, 'lon': lon}) as Map<String, dynamic>?;
    }
    final db=_db; if(db==null)return null;
    final exact=await _nearby(db,lat,lon,60,['house','poi']);
    final match=_nearest(exact,lat,lon,60); if(match!=null)return match;
    final fallback=await _nearby(db,lat,lon,250,['street','suburb','place']);
    return _nearest(fallback,lat,lon,250);
  }

  Future<List<Map<String,Object?>>> _nearby(sqlite.Database db,double lat,double lon,double radius,List<String> types) async {
    final dLat=radius/110540, cosLat=math.cos(lat*math.pi/180).abs().clamp(0.05,1.0), dLon=radius/(111320*cosLat);
    final minLat=((lat-dLat)/_cell).floor(), maxLat=((lat+dLat)/_cell).floor();
    final minLon=((lon-dLon)/_cell).floor(), maxLon=((lon+dLon)/_cell).floor();
    final marks=List.filled(types.length,'?').join(',');
    return db.select('SELECT DISTINCT p.* FROM place_grid g JOIN places p ON p.id=g.place_id WHERE g.lat_cell BETWEEN ? AND ? AND g.lon_cell BETWEEN ? AND ? AND p.type IN ($marks)',
      [minLat,maxLat,minLon,maxLon,...types]).map((row)=>Map<String,Object?>.from(row)).toList();
  }

  Map<String,dynamic>? _nearest(List<Map<String,Object?>> rows,double lat,double lon,double radius) {
    Map<String,dynamic>? best; var bestD=radius;
    for(final row in rows) { final d=_rowDistance(row,lat,lon); if(d<=bestD){bestD=d;best=_feature(row);} }
    if(best!=null)(best['properties'] as Map<String,dynamic>)['distance_m']=bestD;
    return best;
  }

  Map<String,dynamic> _feature(Map<String,Object?> row) {
    final kind=row['type']?.toString()??'address', title=row['display_title']?.toString()??row['name']?.toString()??'';
    return {'type':'Feature','properties':{
      'name':title,'display_title':title,'street':row['street'],'housenumber':row['housenumber'],
      'district':row['district'],'city':row['city'],'subtitle':row['subtitle'],'kind':kind,
      'priority':row['priority'],'local':true,'source':'Bake Geocoder'
    },'geometry':{'type':'Point','coordinates':[row['lon'],row['lat']]}};
  }

  double _rowDistance(Map<String,Object?> row,double lat,double lon) {
    final raw=row['geometry_json']?.toString();
    if(raw!=null&&raw.isNotEmpty)try {
      final pts=(jsonDecode(raw) as List).whereType<List>().where((v)=>v.length>=2&&v[0] is num&&v[1] is num)
        .map((v)=>[(v[0] as num).toDouble(),(v[1] as num).toDouble()]).toList();
      if(pts.length>=2) {
        if (row['type'] == 'suburb' || row['type'] == 'place') {
          var inside = false;
          for (var i = 0, j = pts.length - 1; i < pts.length; j = i++) {
            final xi = pts[i][0], yi = pts[i][1];
            final xj = pts[j][0], yj = pts[j][1];
            if (((yi > lat) != (yj > lat)) &&
                lon < (xj - xi) * (lat - yi) / (yj - yi) + xi) {
              inside = !inside;
            }
          }
          if (inside) return 0;
        }
        final sx=111320*math.cos(lat*math.pi/180); const sy=110540.0; var best=double.infinity;
        for(var i=0;i<pts.length-1;i++){
          final ax=(pts[i][0]-lon)*sx, ay=(pts[i][1]-lat)*sy, bx=(pts[i+1][0]-lon)*sx, by=(pts[i+1][1]-lat)*sy;
          final dx=bx-ax,dy=by-ay,len=dx*dx+dy*dy;
          final t=len<0.0001?0.0:(-(ax*dx+ay*dy)/len).clamp(0.0,1.0);
          best=math.min(best,math.sqrt(math.pow(ax+t*dx,2)+math.pow(ay+t*dy,2))).toDouble();
        }
        return best;
      }
    } catch (_) {}
    return _distanceBetween(lat, lon, (row['lat'] as num).toDouble(), (row['lon'] as num).toDouble());
  }

  double _distanceBetween(double lat1, double lon1, double lat2, double lon2) {
    const radius = 6371000.0;
    final p1 = lat1 * math.pi / 180;
    final p2 = lat2 * math.pi / 180;
    final dp = (lat2 - lat1) * math.pi / 180;
    final dl = (lon2 - lon1) * math.pi / 180;
    final a = math.pow(math.sin(dp / 2), 2) +
        math.cos(p1) * math.cos(p2) * math.pow(math.sin(dl / 2), 2);
    return 2 * radius * math.asin(math.sqrt(a.clamp(0.0, 1.0)));
  }

  double _distance(Map<String,dynamic> f,double? lat,double? lon) {
    if(lat==null||lon==null)return double.infinity;
    final c=(f['geometry'] as Map)['coordinates'] as List;
    return _distanceBetween(lat, lon, (c[1] as num).toDouble(), (c[0] as num).toDouble());
  }
  Future<void> close() async {
    final worker = _workerPort;
    if (worker != null) {
      final reply = ReceivePort();
      worker.send(['close', <String, dynamic>{}, reply.sendPort]);
      try { await reply.first; } catch (_) {}
      reply.close();
    }
    _workerPort = null;
    _db?.dispose();
    _db = null;
  }
}


int _validateDatabaseFile(String path) {
  final db = sqlite.sqlite3.open(path, mode: sqlite.OpenMode.readOnly);
  try {
    final tables = db.select(
      "SELECT name FROM sqlite_master WHERE type='table' AND name IN ('places','place_tokens','place_grid')",
    );
    final names = tables.map((row) => row['name']).toSet();
    if (!names.contains('places') || !names.contains('place_tokens') || !names.contains('place_grid')) {
      throw const FormatException('Это не полная база Bake Geocoder.');
    }
    final count = db.select('SELECT COUNT(*) AS n FROM places').first['n'] as int;
    if (count == 0) throw const FormatException('В базе нет адресных объектов.');
    return count;
  } finally {
    db.dispose();
  }
}
