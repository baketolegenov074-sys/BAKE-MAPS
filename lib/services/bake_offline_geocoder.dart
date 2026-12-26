import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:geolocator/geolocator.dart';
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
  bool get isReady => _db != null;

  Future<void> initialize() async {
    if (_db != null) return;
    await applyWorkaroundToOpenSqlite3OnOldAndroidVersions();
    try {
      final sharedPath = await _sharedChannel.invokeMethod<String>('copySharedAddressDbToCache');
      if (sharedPath != null) {
        final sharedFile = File(sharedPath);
        if (await sharedFile.exists() && await sharedFile.length() > 100) {
          try {
            _open(sharedFile.path);
            return;
          } catch (_) {
            // An invalid shared copy must not prevent the existing private DB fallback.
          }
        }
      }
    } catch (_) {
      // Keep the existing private import path available if ADMIN folder access is absent.
    }
    final docs = await getApplicationDocumentsDirectory();
    final file = File(p.join(docs.path, 'BAKE_MAPS', 'addresses.db'));
    if (await file.exists() && await file.length() > 0) _open(file.path);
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

    sqlite.Database? validation;
    try {
      validation = sqlite.sqlite3.open(part.path, mode: sqlite.OpenMode.readOnly);
      final tables = validation.select(
        "SELECT name FROM sqlite_master WHERE type='table' AND name IN ('places','place_tokens','place_grid')",
      );
      final names = tables.map((row) => row['name']).toSet();
      if (!names.contains('places') || !names.contains('place_tokens') || !names.contains('place_grid')) {
        throw const FormatException('Это не полная база Bake Geocoder.');
      }
      final count = validation.select('SELECT COUNT(*) AS n FROM places').first['n'] as int;
      if (count == 0) throw const FormatException('В базе нет адресных объектов.');
      validation.dispose();
      validation = null;

      _db?.dispose();
      _db = null;
      if (await backup.exists()) await backup.delete();
      if (await target.exists()) await target.rename(backup.path);
      try {
        await part.rename(target.path);
      } catch (_) {
        if (await backup.exists()) await backup.rename(target.path);
        rethrow;
      }
      try {
        _open(target.path);
      } catch (_) {
        if (await target.exists()) await target.delete();
        if (await backup.exists()) await backup.rename(target.path);
        rethrow;
      }
      if (await backup.exists()) await backup.delete();
      return count;
    } catch (_) {
      validation?.dispose();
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
    await initialize(); final db=_db; if(db==null)return [];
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
    await initialize(); final db=_db; if(db==null)return null;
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
    return Geolocator.distanceBetween(lat,lon,(row['lat'] as num).toDouble(),(row['lon'] as num).toDouble());
  }

  double _distance(Map<String,dynamic> f,double? lat,double? lon) {
    if(lat==null||lon==null)return double.infinity;
    final c=(f['geometry'] as Map)['coordinates'] as List;
    return Geolocator.distanceBetween(lat,lon,(c[1] as num).toDouble(),(c[0] as num).toDouble());
  }
  Future<void> close() async { _db?.dispose(); _db=null; }
}
