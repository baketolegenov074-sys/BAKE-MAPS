import 'dart:convert';
import 'package:archive/archive_io.dart';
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
    // Prefer the database explicitly imported by the user into this app.
    // ADMIN's shared copy is only a fallback when no private database exists.
    if (databasePath == null) {
      final docs = await getApplicationDocumentsDirectory();
      final file = File(p.join(docs.path, 'BAKE_MAPS', 'addresses.db'));
      if (await file.exists() && await file.length() > 100) databasePath = file.path;
    }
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
        // No shared database; offline geocoder remains unavailable until imported.
      }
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
    if (!await source.exists()) throw const FileSystemException('Выбранный файл не найден.');
    if (await source.length() == 0) throw const FormatException('Выбранный файл пустой (0 МБ).');
    await applyWorkaroundToOpenSqlite3OnOldAndroidVersions();
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docs.path, 'BAKE_MAPS')); await dir.create(recursive: true);
    final target = File(p.join(dir.path, 'addresses.db'));
    final part = File(target.path + '.part'); final backup = File(target.path + '.previous');
    if (await part.exists()) await part.delete();
    final h = await source.open(); final magic = await h.read(4); await h.close();
    final gz = magic.length >= 2 && magic[0] == 0x1f && magic[1] == 0x8b;
    final zip = magic.length >= 2 && magic[0] == 0x50 && magic[1] == 0x4b;
    try {
      if (gz) { await gzip.decoder.bind(source.openRead()).pipe(part.openWrite()); }
      else if (zip) {
        final input = InputFileStream(source.path);
        try {
          final archive = ZipDecoder().decodeStream(input, verify: true, throwOnError: true);
          final entries = archive.files.where((e) => e.isFile && p.basename(e.name).toLowerCase() == 'addresses.db');
          if (entries.isEmpty) throw const FormatException('В ZIP-архиве не найден файл addresses.db.');
          final output = OutputFileStream(part.path);
          try { entries.first.writeContent(output); } finally { output.closeSync(); }
        } finally { input.closeSync(); }
      } else { await source.openRead().pipe(part.openWrite()); }
      final size = await part.length(); final hf = await part.open(); final header = await hf.read(16); await hf.close();
      const expected = <int>[0x53,0x51,0x4c,0x69,0x74,0x65,0x20,0x66,0x6f,0x72,0x6d,0x61,0x74,0x20,0x33,0x00];
      final valid = header.length == 16 && List<int>.generate(16,(n)=>header[n]==expected[n]?1:0).every((v)=>v==1);
      if (size < 100 || !valid) {
        final hex = header.map((b)=>b.toRadixString(16).padLeft(2,'0')).join(' ');
        throw FormatException('Файл повреждён или не является базой SQLite. Скопировано: ${(size/1048576).toStringAsFixed(2)} МБ; первые байты: ${hex.isEmpty?'(нет)':hex}. Скачайте базу заново.');
      }
      final count = await Isolate.run(() => _validateDatabaseFile(part.path));
      await close(); if (await backup.exists()) await backup.delete(); if (await target.exists()) await target.rename(backup.path);
      try { await part.rename(target.path); await _initializeWorker(target.path); if (!isReady) throw const FormatException('Не удалось открыть базу Bake Geocoder.'); }
      catch (_) { await close(); if (await target.exists()) await target.delete(); if (await backup.exists()) { await backup.rename(target.path); await _initializeWorker(target.path); } rethrow; }
      if (await backup.exists()) await backup.delete(); return count;
    } catch (_) { if (await part.exists()) await part.delete(); rethrow; }
  }
  void _open(String path) {
    final db = sqlite.sqlite3.open(path, mode: sqlite.OpenMode.readOnly);
    _validateBakeGeocoderSchema(db);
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
    const generic={'мкр','мкрн','микрорайон','ул','улица','пр','проспект','дом','д'};
    // Dart's \\w is ASCII-oriented here; explicitly include Russian and Kazakh
    // letters so Cyrillic queries are tokenized instead of returning no results.
    final rawTokens=RegExp(r'[0-9a-zа-яәғқңөұүһі]+', unicode:true)
      .allMatches(query.toLowerCase())
      .map((m)=>m.group(0)!)
      .where((raw)=>!generic.contains(normalize(raw)))
      .toList();
    if(rawTokens.isEmpty)return [];
    final groups=<String>[];
    for(final raw in rawTokens) {
      final variants=<String>{raw, ...normalize(raw).split(' ')}..removeWhere((v)=>v.isEmpty);
      if(variants.isEmpty)continue;
      groups.add('('+variants.map((v)=>'"'+v.replaceAll('"','""')+'"*').join(' OR ')+')');
    }
    if(groups.isEmpty)return [];
    final match=groups.join(' AND ');
    final rows=db.select(
      'SELECT p.* FROM places_fts JOIN places p ON p.id=places_fts.rowid WHERE places_fts MATCH ? LIMIT ?',
      [match,math.max(limit*50,1500)],
    ).map((row)=>Map<String,Object?>.from(row)).toList();
    final result=rows.map(_feature).toList();
    final requestedHouseNumbers=rawTokens.where((v)=>RegExp(r'^[0-9]+[a-zа-я]?$').hasMatch(v)).toSet();
    final normalizedQuery=normalize(query);
    result.sort((a,b) {
      final ap=a['properties'] as Map<String,dynamic>, bp=b['properties'] as Map<String,dynamic>;
      final ah=normalize((ap['housenumber']??'').toString());
      final bh=normalize((bp['housenumber']??'').toString());
      final aHouse=requestedHouseNumbers.any((v)=>ah==normalize(v));
      final bHouse=requestedHouseNumbers.any((v)=>bh==normalize(v));
      if(aHouse!=bHouse)return aHouse?-1:1;
      final ae=normalize((ap['display_title']??ap['name']??'').toString())==normalizedQuery;
      final be=normalize((bp['display_title']??bp['name']??'').toString())==normalizedQuery;
      if(ae!=be)return ae?-1:1;
      final pri=((bp['priority'] as num?)?.toDouble()??0).compareTo((ap['priority'] as num?)?.toDouble()??0);
      if(pri!=0)return pri;
      return _distance(a,userLat,userLon).compareTo(_distance(b,userLat,userLon));
    });
    final seen=<String>{}, unique=<Map<String,dynamic>>[];
    for(final feature in result) {
      final p=feature['properties'] as Map<String,dynamic>;
      final key=[p['kind'],p['display_title'],p['city'],p['district'],p['housenumber']].join('|').toLowerCase();
      if(seen.add(key))unique.add(feature);
      if(unique.length>=limit)break;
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

    final radius=250.0;
    final dLat=radius/110574.0;
    final cosLat=math.cos(lat*math.pi/180).abs().clamp(0.05,1.0);
    final dLon=radius/(111320*cosLat);
    final roads=db.select(
      "SELECT * FROM roads WHERE TRIM(name)<>'' AND min_lat<=? AND max_lat>=? AND min_lon<=? AND max_lon>=?",
      [lat+dLat,lat-dLat,lon+dLon,lon-dLon],
    ).map((row)=>Map<String,Object?>.from(row)).toList();
    Map<String,Object?>? nearestRoad;
    var nearestDistance=radius;
    for(final road in roads) {
      final distance=_rowDistance(road,lat,lon);
      if(distance<=nearestDistance){nearestDistance=distance;nearestRoad=road;}
    }
    if(nearestRoad!=null) {
      final road=Map<String,Object?>.from(nearestRoad);
      road['kind']='street'; road['lat']=lat; road['lon']=lon;
      road['address']=road['name']; road['street']=road['name'];
      final feature=_feature(road);
      (feature['properties'] as Map<String,dynamic>)['distance_m']=nearestDistance;
      return feature;
    }
    return null;
  }

  Future<List<Map<String,Object?>>> _nearby(sqlite.Database db,double lat,double lon,double radius,List<String> types) async {
    final dLat=radius/110540.0;
    final cosLat=math.cos(lat*math.pi/180).abs().clamp(0.05,1.0);
    final dLon=radius/(111320.0*cosLat);
    final minLat=((lat-dLat+90)*100).floor(), maxLat=((lat+dLat+90)*100).floor();
    final minLon=((lon-dLon+180)*100).floor(), maxLon=((lon+dLon+180)*100).floor();
    final cells=<int>[];
    for(var y=minLat;y<=maxLat;y++) {
      for(var x=minLon;x<=maxLon;x++) cells.add(y*100000+x);
    }
    final cellMarks=List.filled(cells.length,'?').join(',');
    final typeMarks=List.filled(types.length,'?').join(',');
    return db.select(
      'SELECT DISTINCT p.* FROM place_grid g JOIN places p ON p.id=g.place_id WHERE g.cell_id IN ($cellMarks) AND p.kind IN ($typeMarks)',
      [...cells,...types],
    ).map((row)=>Map<String,Object?>.from(row)).toList();
  }

  Map<String,dynamic>? _nearest(List<Map<String,Object?>> rows,double lat,double lon,double radius) {
    Map<String,dynamic>? best; var bestD=radius;
    for(final row in rows) {
      final d=_rowDistance(row,lat,lon);
      if(d<=bestD){bestD=d;best=_feature(row);}
    }
    if(best!=null)(best['properties'] as Map<String,dynamic>)['distance_m']=bestD;
    return best;
  }

  Map<String,dynamic> _feature(Map<String,Object?> row) {
    final kind=row['kind']?.toString()??'address';
    final title=(row['name']?.toString().trim().isNotEmpty==true)
      ? row['name'].toString()
      : (row['name_ru']?.toString().trim().isNotEmpty==true)
        ? row['name_ru'].toString()
        : (row['name_kk']?.toString()??'');
    final street=row['street']?.toString()??'';
    final house=row['house_number']?.toString()??'';
    final district=row['district']?.toString()??'';
    final city=row['city']?.toString()??'';
    final address=row['address']?.toString()??'';
    final lat=(row['lat'] as num?)?.toDouble()??0.0;
    final lon=(row['lon'] as num?)?.toDouble()??0.0;
    final importance=(row['importance'] as num?)?.toDouble()??0.0;
    return {'type':'Feature','properties':{
      'name':title,'display_title':title,'street':street,'housenumber':house,
      'district':district,'city':city,'subtitle':[district,city].where((v)=>v.isNotEmpty).join(', '),
      'address':address,'kind':kind,'priority':importance,'local':true,'source':'Bake Geocoder'
    },'geometry':{'type':'Point','coordinates':[lon,lat]}};
  }

  double _rowDistance(Map<String,Object?> row,double lat,double lon) {
    final raw=row['geometry']?.toString()??row['geometry_json']?.toString();
    if(raw!=null&&raw.isNotEmpty)try {
      final pts=(jsonDecode(raw) as List).whereType<List>().where((v)=>v.length>=2&&v[0] is num&&v[1] is num)
        .map((v)=>[(v[0] as num).toDouble(),(v[1] as num).toDouble()]).toList();
      if(pts.length>=2) {
        if(row['kind']=='suburb'||row['kind']=='place') {
          var inside=false;
          for(var i=0,j=pts.length-1;i<pts.length;j=i++) {
            final xi=pts[i][0],yi=pts[i][1],xj=pts[j][0],yj=pts[j][1];
            if(((yi>lat)!=(yj>lat))&&lon<(xj-xi)*(lat-yi)/(yj-yi)+xi)inside=!inside;
          }
          if(inside)return 0;
        }
        final sx=111320*math.cos(lat*math.pi/180); const sy=110540.0;
        var best=double.infinity;
        for(var i=0;i<pts.length-1;i++) {
          final ax=(pts[i][0]-lon)*sx, ay=(pts[i][1]-lat)*sy;
          final bx=(pts[i+1][0]-lon)*sx, by=(pts[i+1][1]-lat)*sy;
          final dx=bx-ax,dy=by-ay,len=dx*dx+dy*dy;
          final t=len<0.0001?0.0:(-(ax*dx+ay*dy)/len).clamp(0.0,1.0);
          best=math.min(best,math.sqrt(math.pow(ax+t*dx,2)+math.pow(ay+t*dy,2))).toDouble();
        }
        return best;
      }
    } catch (_) {}
    final rowLat=(row['lat'] as num?)?.toDouble();
    final rowLon=(row['lon'] as num?)?.toDouble();
    if(rowLat==null||rowLon==null)return double.infinity;
    return _distanceBetween(lat,lon,rowLat,rowLon);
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



void _validateBakeGeocoderSchema(sqlite.Database db) {
  final tables=db.select("SELECT name FROM sqlite_master WHERE type='table'").map((r)=>r['name'].toString()).toSet();
  const required={'places','places_fts','roads','districts','place_grid'};
  if(!tables.containsAll(required)) throw const FormatException('Не найдена полная схема Bake Geocoder (places/FTS/roads/districts/place_grid).');
  final columns=<String,Set<String>>{};
  for(final table in ['places','roads','place_grid']) {
    columns[table]=db.select('PRAGMA table_info($table)').map((r)=>r['name'].toString()).toSet();
  }
  const expected={
    'places':{'id','kind','name','name_ru','name_kk','address','house_number','street','district','city','lat','lon','importance'},
    'roads':{'name','geometry','min_lat','max_lat','min_lon','max_lon'},
    'place_grid':{'cell_id','place_id'},
  };
  for(final entry in expected.entries) {
    if(!columns[entry.key]!.containsAll(entry.value)) {
      throw FormatException('Несовместимая схема таблицы ${entry.key}.');
    }
  }
}


int _validateDatabaseFile(String path) {
  final db = sqlite.sqlite3.open(path, mode: sqlite.OpenMode.readOnly);
  try {
    _validateBakeGeocoderSchema(db);
    final count = db.select('SELECT COUNT(*) AS n FROM places').first['n'] as int;
    if (count == 0) throw const FormatException('В базе нет адресных объектов.');
    return count;
  } finally {
    db.dispose();
  }
}
).hasMatch(v)).toSet();
    final normalizedQuery=normalize(query);
    result.sort((a,b) {
      final ap=a['properties'] as Map<String,dynamic>, bp=b['properties'] as Map<String,dynamic>;
      final ah=normalize((ap['housenumber']??'').toString());
      final bh=normalize((bp['housenumber']??'').toString());
      final aHouse=requestedHouseNumbers.any((v)=>ah==normalize(v));
      final bHouse=requestedHouseNumbers.any((v)=>bh==normalize(v));
      if(aHouse!=bHouse)return aHouse?-1:1;
      final ae=normalize((ap['display_title']??ap['name']??'').toString())==normalizedQuery;
      final be=normalize((bp['display_title']??bp['name']??'').toString())==normalizedQuery;
      if(ae!=be)return ae?-1:1;
      final pri=((bp['priority'] as num?)?.toDouble()??0).compareTo((ap['priority'] as num?)?.toDouble()??0);
      if(pri!=0)return pri;
      return _distance(a,userLat,userLon).compareTo(_distance(b,userLat,userLon));
    });
    final seen=<String>{}, unique=<Map<String,dynamic>>[];
    for(final feature in result) {
      final p=feature['properties'] as Map<String,dynamic>;
      final key=[p['kind'],p['display_title'],p['city'],p['district'],p['housenumber']].join('|').toLowerCase();
      if(seen.add(key))unique.add(feature);
      if(unique.length>=limit)break;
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

    final radius=250.0;
    final dLat=radius/110574.0;
    final cosLat=math.cos(lat*math.pi/180).abs().clamp(0.05,1.0);
    final dLon=radius/(111320*cosLat);
    final roads=db.select(
      "SELECT * FROM roads WHERE TRIM(name)<>'' AND min_lat<=? AND max_lat>=? AND min_lon<=? AND max_lon>=?",
      [lat+dLat,lat-dLat,lon+dLon,lon-dLon],
    ).map((row)=>Map<String,Object?>.from(row)).toList();
    Map<String,Object?>? nearestRoad;
    var nearestDistance=radius;
    for(final road in roads) {
      final distance=_rowDistance(road,lat,lon);
      if(distance<=nearestDistance){nearestDistance=distance;nearestRoad=road;}
    }
    if(nearestRoad!=null) {
      final road=Map<String,Object?>.from(nearestRoad);
      road['kind']='street'; road['lat']=lat; road['lon']=lon;
      road['address']=road['name']; road['street']=road['name'];
      final feature=_feature(road);
      (feature['properties'] as Map<String,dynamic>)['distance_m']=nearestDistance;
      return feature;
    }
    return null;
  }

  Future<List<Map<String,Object?>>> _nearby(sqlite.Database db,double lat,double lon,double radius,List<String> types) async {
    final dLat=radius/110540.0;
    final cosLat=math.cos(lat*math.pi/180).abs().clamp(0.05,1.0);
    final dLon=radius/(111320.0*cosLat);
    final minLat=((lat-dLat+90)*100).floor(), maxLat=((lat+dLat+90)*100).floor();
    final minLon=((lon-dLon+180)*100).floor(), maxLon=((lon+dLon+180)*100).floor();
    final cells=<int>[];
    for(var y=minLat;y<=maxLat;y++) {
      for(var x=minLon;x<=maxLon;x++) cells.add(y*100000+x);
    }
    final cellMarks=List.filled(cells.length,'?').join(',');
    final typeMarks=List.filled(types.length,'?').join(',');
    return db.select(
      'SELECT DISTINCT p.* FROM place_grid g JOIN places p ON p.id=g.place_id WHERE g.cell_id IN ($cellMarks) AND p.kind IN ($typeMarks)',
      [...cells,...types],
    ).map((row)=>Map<String,Object?>.from(row)).toList();
  }

  Map<String,dynamic>? _nearest(List<Map<String,Object?>> rows,double lat,double lon,double radius) {
    Map<String,dynamic>? best; var bestD=radius;
    for(final row in rows) {
      final d=_rowDistance(row,lat,lon);
      if(d<=bestD){bestD=d;best=_feature(row);}
    }
    if(best!=null)(best['properties'] as Map<String,dynamic>)['distance_m']=bestD;
    return best;
  }

  Map<String,dynamic> _feature(Map<String,Object?> row) {
    final kind=row['kind']?.toString()??'address';
    final title=(row['name']?.toString().trim().isNotEmpty==true)
      ? row['name'].toString()
      : (row['name_ru']?.toString().trim().isNotEmpty==true)
        ? row['name_ru'].toString()
        : (row['name_kk']?.toString()??'');
    final street=row['street']?.toString()??'';
    final house=row['house_number']?.toString()??'';
    final district=row['district']?.toString()??'';
    final city=row['city']?.toString()??'';
    final address=row['address']?.toString()??'';
    final lat=(row['lat'] as num?)?.toDouble()??0.0;
    final lon=(row['lon'] as num?)?.toDouble()??0.0;
    final importance=(row['importance'] as num?)?.toDouble()??0.0;
    return {'type':'Feature','properties':{
      'name':title,'display_title':title,'street':street,'housenumber':house,
      'district':district,'city':city,'subtitle':[district,city].where((v)=>v.isNotEmpty).join(', '),
      'address':address,'kind':kind,'priority':importance,'local':true,'source':'Bake Geocoder'
    },'geometry':{'type':'Point','coordinates':[lon,lat]}};
  }

  double _rowDistance(Map<String,Object?> row,double lat,double lon) {
    final raw=row['geometry']?.toString()??row['geometry_json']?.toString();
    if(raw!=null&&raw.isNotEmpty)try {
      final pts=(jsonDecode(raw) as List).whereType<List>().where((v)=>v.length>=2&&v[0] is num&&v[1] is num)
        .map((v)=>[(v[0] as num).toDouble(),(v[1] as num).toDouble()]).toList();
      if(pts.length>=2) {
        if(row['kind']=='suburb'||row['kind']=='place') {
          var inside=false;
          for(var i=0,j=pts.length-1;i<pts.length;j=i++) {
            final xi=pts[i][0],yi=pts[i][1],xj=pts[j][0],yj=pts[j][1];
            if(((yi>lat)!=(yj>lat))&&lon<(xj-xi)*(lat-yi)/(yj-yi)+xi)inside=!inside;
          }
          if(inside)return 0;
        }
        final sx=111320*math.cos(lat*math.pi/180); const sy=110540.0;
        var best=double.infinity;
        for(var i=0;i<pts.length-1;i++) {
          final ax=(pts[i][0]-lon)*sx, ay=(pts[i][1]-lat)*sy;
          final bx=(pts[i+1][0]-lon)*sx, by=(pts[i+1][1]-lat)*sy;
          final dx=bx-ax,dy=by-ay,len=dx*dx+dy*dy;
          final t=len<0.0001?0.0:(-(ax*dx+ay*dy)/len).clamp(0.0,1.0);
          best=math.min(best,math.sqrt(math.pow(ax+t*dx,2)+math.pow(ay+t*dy,2))).toDouble();
        }
        return best;
      }
    } catch (_) {}
    final rowLat=(row['lat'] as num?)?.toDouble();
    final rowLon=(row['lon'] as num?)?.toDouble();
    if(rowLat==null||rowLon==null)return double.infinity;
    return _distanceBetween(lat,lon,rowLat,rowLon);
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



void _validateBakeGeocoderSchema(sqlite.Database db) {
  final tables=db.select("SELECT name FROM sqlite_master WHERE type='table'").map((r)=>r['name'].toString()).toSet();
  const required={'places','places_fts','roads','districts','place_grid'};
  if(!tables.containsAll(required)) throw const FormatException('Не найдена полная схема Bake Geocoder (places/FTS/roads/districts/place_grid).');
  final columns=<String,Set<String>>{};
  for(final table in ['places','roads','place_grid']) {
    columns[table]=db.select('PRAGMA table_info($table)').map((r)=>r['name'].toString()).toSet();
  }
  const expected={
    'places':{'id','kind','name','name_ru','name_kk','address','house_number','street','district','city','lat','lon','importance'},
    'roads':{'name','geometry','min_lat','max_lat','min_lon','max_lon'},
    'place_grid':{'cell_id','place_id'},
  };
  for(final entry in expected.entries) {
    if(!columns[entry.key]!.containsAll(entry.value)) {
      throw FormatException('Несовместимая схема таблицы ${entry.key}.');
    }
  }
}


int _validateDatabaseFile(String path) {
  final db = sqlite.sqlite3.open(path, mode: sqlite.OpenMode.readOnly);
  try {
    _validateBakeGeocoderSchema(db);
    final count = db.select('SELECT COUNT(*) AS n FROM places').first['n'] as int;
    if (count == 0) throw const FormatException('В базе нет адресных объектов.');
    return count;
  } finally {
    db.dispose();
  }
}
