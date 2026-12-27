import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'services/bake_offline_geocoder.dart';

void main(){WidgetsFlutterBinding.ensureInitialized();runApp(const AdminApp());}
class AdminApp extends StatelessWidget{const AdminApp({super.key});@override Widget build(BuildContext c)=>MaterialApp(title:'BAKE MAPS ADMIN',debugShowCheckedModeBanner:false,theme:ThemeData(brightness:Brightness.dark,colorScheme:ColorScheme.fromSeed(seedColor:const Color(0xfff2c94c),brightness:Brightness.dark),useMaterial3:true),home:const AdminScreen());}
class Kind{final String id,title,geometry;final IconData icon;const Kind(this.id,this.title,this.geometry,this.icon);}
const kinds=[
Kind('camera','Камера','Point',Icons.videocam),Kind('street','Название улицы','LineString',Icons.add_road),Kind('sidewalk','Пешеходная дорожка','LineString',Icons.directions_walk),Kind('bus_stop','Остановка','Point',Icons.directions_bus),Kind('house_number','Номер дома','Point',Icons.home),Kind('building','Здание','Polygon',Icons.apartment),Kind('district','Микрорайон / район','Polygon',Icons.location_city),Kind('school','Школа','Point',Icons.school),Kind('hospital','Больница','Point',Icons.local_hospital),Kind('parking','Парковка','Polygon',Icons.local_parking),Kind('shop','Магазин / объект','Point',Icons.store),Kind('traffic_light','Светофор','Point',Icons.traffic),Kind('crossing','Пешеходный переход','LineString',Icons.directions_walk),Kind('road_sign','Дорожный знак','Point',Icons.warning_amber),Kind('park','Парк / зелёная зона','Polygon',Icons.park)];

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
      final latRad = (lat1 + lat2) * 0.5 * pi / 180;
      final dx = (lon2 - lon1) * 111320 * cos(latRad);
      final dy = (lat2 - lat1) * 110540;
      final length = sqrt(dx * dx + dy * dy);
      if (length < 0.5) continue;
      final tx = dx / length;
      final ty = dy / length;
      final nx = -ty;
      final ny = tx;
      final count = (length / 0.8).floor().clamp(4, 20).toInt();
      final spacing = length / (count + 1);
      List<double> point(double east, double north) => [
        lon1 + east / (111320 * cos(latRad)),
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
      final latRad = lat * pi / 180;
      final ring = <List<double>>[[lon, lat]];
      for (var step = 0; step <= 24; step++) {
        final angle = (bearing - viewAngle / 2 + viewAngle * step / 24) * pi / 180;
        final east = sin(angle) * range;
        final north = cos(angle) * range;
        ring.add([
          lon + east / (111320 * cos(latRad)),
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

class AdminScreen extends StatefulWidget{const AdminScreen({super.key});@override State<AdminScreen> createState()=>_AdminState();}
class _AdminState extends State<AdminScreen> with WidgetsBindingObserver{
static const sharedChannel=MethodChannel('com.bakemaps.admin/pmtiles');
MapLibreMapController? mapController;
final GlobalKey _mapKey=GlobalKey();
Circle? gpsCircle;
Position? currentPosition;
StreamSubscription<Position>? gpsSubscription;
String? style,error;bool busy=false,loaded=false,sharedReady=false,precisionMode=false;static const mapName='kazakhstan.pmtiles';final features=<Map<String,dynamic>>[];final vertices=<LatLng>[];Kind? drawing;
Future<File> changesFile()async{final d=await getApplicationDocumentsDirectory();final f=Directory(d.path+'/BAKE_MAPS_ADMIN');await f.create(recursive:true);return File(f.path+'/changes.geojson');}
@override void initState(){super.initState();WidgetsBinding.instance.addObserver(this);unawaited(BakeOfflineGeocoder.instance.initialize().catchError((_){ }));readChanges();loadMap();}
@override void didChangeAppLifecycleState(AppLifecycleState state){if(state==AppLifecycleState.resumed)readChanges();}
@override void dispose(){gpsSubscription?.cancel();WidgetsBinding.instance.removeObserver(this);super.dispose();}
Future<void> readChanges()async{try{sharedReady=await sharedChannel.invokeMethod<bool>('hasSharedFolder')??false;if(!sharedReady){features.clear();if(mounted)setState((){});return;}final raw=await sharedChannel.invokeMethod<String>('readSharedEdits');final j=raw==null?{'features':<dynamic> []}:jsonDecode(raw);if(j['features'] is List){features..clear()..addAll((j['features'] as List).whereType<Map>().map((e)=>Map<String,dynamic>.from(e)));}if(style!=null)await refresh();if(mounted)setState((){});}catch(e){sharedReady=false;if(mounted)setState(()=>error='Подключите общую папку: $e');}}
Future<void> loadMap()async{try{final d=await getApplicationDocumentsDirectory();final f=File(d.path+'/BAKE_MAPS/'+mapName);if(await f.exists()){await sharedChannel.invokeMethod<bool>('setPmtilesPath',{'path':f.path});await applyMap(f);}}catch(e){if(mounted)setState(()=>error=e.toString());}}
Future<void> registerBusStopImage()async{
final controller=mapController;if(controller==null)return;
const size=28.0;final recorder=ui.PictureRecorder();final canvas=ui.Canvas(recorder);const bounds=ui.Rect.fromLTWH(0,0,size,size);
final bluePaint=ui.Paint()..color=const ui.Color(0xFF1565C0);
final whitePaint=ui.Paint()..color=const ui.Color(0xFFFFFFFF)..style=ui.PaintingStyle.stroke..strokeWidth=1.5..strokeCap=ui.StrokeCap.round..strokeJoin=ui.StrokeJoin.round;
canvas.drawRRect(ui.RRect.fromRectAndRadius(bounds.deflate(1),const ui.Radius.circular(6)),bluePaint);
canvas.drawRRect(ui.RRect.fromRectAndRadius(bounds.deflate(1.5),const ui.Radius.circular(6)),whitePaint);
final shelter=ui.Path()..moveTo(6.5,11)..lineTo(21.5,11)..lineTo(19.5,7)..lineTo(8.5,7)..close()..moveTo(8,11)..lineTo(8,22)..moveTo(20,11)..lineTo(20,22)..moveTo(8,17)..lineTo(20,17)..moveTo(9,19)..lineTo(19,19)..moveTo(10,19)..lineTo(10,22)..moveTo(18,19)..lineTo(18,22);
canvas.drawPath(shelter,whitePaint);
final picture=recorder.endRecording();final image=await picture.toImage(28,28);final data=await image.toByteData(format:ui.ImageByteFormat.png);picture.dispose();image.dispose();if(data==null)return;await controller.addImage('bake_bus_stop',data.buffer.asUint8List());
}
Future<void> applyMap(File file)async{final s=jsonDecode(await rootBundle.loadString('assets/styles/bake-maps.json')) as Map<String,dynamic>;final src=s['sources'] as Map<String,dynamic>;src['bake-neighborhood-labels']['data']=jsonDecode(await rootBundle.loadString('data/import/osm-neighborhood-labels.geojson'));src['bake-kazakhstan']['url']='pmtiles://'+Uri.file(file.path).toString();src['bake-admin-edits']={'type':'geojson','data':{'type':'FeatureCollection','features':_featuresForMap(features)}};(s['layers'] as List).addAll([
{'id':'bake-edit-fill','type':'fill','source':'bake-admin-edits','filter':['==',['geometry-type'],'Polygon'],'paint':{'fill-color':'#e9b83f','fill-opacity':0.22}},
 {'id':'bake-edit-camera-coverage','type':'fill','source':'bake-admin-edits','filter':['==',['get','kind'],'camera_coverage'],'paint':{'fill-color':'#7B1FA2','fill-opacity':0.18,'fill-outline-color':'#7B1FA2'}},
 {'id':'bake-edit-crossing-zebra','type':'fill','source':'bake-admin-edits','filter':['==',['get','kind'],'crossing_zebra'],'paint':{'fill-color':'#FFFFFF','fill-opacity':0.98,'fill-outline-color':'#555555'}},
{'id':'bake-edit-line','type':'line','source':'bake-admin-edits','filter':['all',['==',['geometry-type'],'LineString'],['!=',['get','kind'],'crossing'],['!=',['get','kind'],'street']],'paint':{'line-color':'#2878B8','line-width':['interpolate',['linear'],['zoom'],10,1.3,13,2.4,16,3.4,19,4.8,22,7]}},
{'id':'bake-edit-point-marker','type':'circle','source':'bake-admin-edits','filter':['all',['==',['geometry-type'],'Point'],['!=',['get','kind'],'street'],['!=',['get','kind'],'bus_stop'],['!=',['get','kind'],'house_number'],['!=',['get','kind'],'camera'],['!=',['get','kind'],'traffic_light'],['!=',['get','kind'],'road_sign'],['!=',['get','kind'],'speed_bump']],'paint':{'circle-radius':['interpolate',['linear'],['zoom'],8,2,12,4,16,6,19,7],'circle-color':['match',['get','kind'],'school','#2E7D32','hospital','#C62828','shop','#EF6C00','crossing','#00838F','parking','#455A64','#F2C94C'],'circle-stroke-color':'#FFFFFF','circle-stroke-width':1.5}},
{'id':'bake-edit-bus-stop-icon','type':'symbol','source':'bake-admin-edits','minzoom':12,'filter':['all',['==',['geometry-type'],'Point'],['==',['get','kind'],'bus_stop']],'layout':{'icon-image':'bake_bus_stop','icon-size':['interpolate',['linear'],['zoom'],12,1.44,16,1.8,19,2.16],'icon-anchor':'center','icon-allow-overlap':true,'icon-ignore-placement':false}},
{'id':'bake-edit-bus-stop-label','type':'symbol','source':'bake-admin-edits','minzoom':13,'filter':['all',['==',['geometry-type'],'Point'],['==',['get','kind'],'bus_stop']],'layout':{'text-field':['coalesce',['get','name:ru'],['get','name:kk'],['get','name'],''],'text-font':['Open Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],14.5,10.5,17,14],'text-offset':[0,1.3],'text-anchor':'top','text-max-width':11,'text-allow-overlap':false,'text-ignore-placement':false},'paint':{'text-color':'#202020','text-halo-color':'#FFFFFF','text-halo-width':1.6}},
{'id':'bake-edit-house-number-label','type':'symbol','source':'bake-admin-edits','minzoom':16,'filter':['all',['==',['geometry-type'],'Point'],['==',['get','kind'],'house_number']],'layout':{'text-field':['coalesce',['get','number'],''],'text-font':['Open Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],16,9,18,11,19,12],'text-offset':[0,0.45],'text-anchor':'top','text-max-width':5,'text-allow-overlap':false,'text-ignore-placement':false},'paint':{'text-color':'#202020','text-halo-color':'#FFFFFF','text-halo-width':1.6}},
{'id':'bake-edit-point-label','type':'symbol','source':'bake-admin-edits','minzoom':10,'filter':['all',['==',['geometry-type'],'Point'],['!=',['get','kind'],'camera'],['!=',['get','kind'],'traffic_light'],['!=',['get','kind'],'road_sign'],['!=',['get','kind'],'speed_bump'],['!=',['get','kind'],'bus_stop'],['!=',['get','kind'],'house_number']],'layout':{'text-field':['coalesce',['get','name'],['get','kind_label'],''],'text-font':['Open Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],10,7,13,9,16,11,19,13],'text-offset':[0,1.3],'text-anchor':'top','text-max-width':11,'text-allow-overlap':false,'text-ignore-placement':false},'paint':{'text-color':'#202020','text-halo-color':'#FFFFFF','text-halo-width':1.6}},
{'id':'bake-edit-line-label','type':'symbol','source':'bake-admin-edits','minzoom':13,'filter':['all',['==',['geometry-type'],'LineString'],['==',['get','kind'],'street']],'layout':{'symbol-placement':'line','text-field':['coalesce',['get','name'],['get','kind_label'],''],'text-size':['interpolate',['linear'],['zoom'],11,7.5,15,10,17,12.5,19,15,22,18],'text-font':['Open Sans Regular'],'text-max-width':10,'text-allow-overlap':false,'text-ignore-placement':false},'paint':{'text-color':'#202020','text-halo-color':'#FFFFFF','text-halo-width':1.6}},
{'id':'bake-edit-area-label','type':'symbol','source':'bake-admin-edits','minzoom':11,'filter':['all',['==',['geometry-type'],'Polygon'],['==',['get','kind'],'district']],'layout':{'text-field':['coalesce',['get','name'],['get','kind_label'],''],'text-size':['interpolate',['linear'],['zoom'],11,8,14,10,17,12,20,14],'text-font':['Open Sans Regular'],'text-max-width':12,'text-allow-overlap':false,'text-ignore-placement':false},'paint':{'text-color':'#202020','text-halo-color':'#FFFFFF','text-halo-width':1.6}},
{'id':'bake-edit-other-line-label','type':'symbol','source':'bake-admin-edits','filter':['all',['==',['geometry-type'],'LineString'],['!=',['get','kind'],'street']],'layout':{'symbol-placement':'line','text-field':['coalesce',['get','name'],['get','kind_label'],''],'text-size':['interpolate',['linear'],['zoom'],10,7,14,9,18,12,20,13],'text-font':['Open Sans Regular'],'text-allow-overlap':false,'text-ignore-placement':false},'paint':{'text-color':'#202020','text-halo-color':'#FFFFFF','text-halo-width':1.6}},
{'id':'bake-edit-other-area-label','type':'symbol','source':'bake-admin-edits','filter':['all',['==',['geometry-type'],'Polygon'],['!=',['get','kind'],'district']],'layout':{'text-field':['coalesce',['get','name'],['get','kind_label'],''],'text-size':['interpolate',['linear'],['zoom'],9,7,13,9,17,12,20,13],'text-font':['Open Sans Regular'],'text-allow-overlap':false,'text-ignore-placement':false},'paint':{'text-color':'#202020','text-halo-color':'#FFFFFF','text-halo-width':1.6}}]);
if(mounted)setState((){style=jsonEncode(s);loaded=false;error=null;});}
Future<void> refresh()async{if(style==null)return;final s=jsonDecode(style!) as Map<String,dynamic>;s['sources']['bake-admin-edits']['data']={'type':'FeatureCollection','features':_featuresForMap(features)};if(mounted)setState(()=>style=jsonEncode(s));}
Future<void> openMap()async{if(busy)return;final p=await FilePicker.pickFiles(type:FileType.custom,allowedExtensions:['pmtiles']);if(p.isEmpty||p.first.path==null)return;setState(()=>busy=true);try{final f=File(p.first.path!);final h=await f.open();final m=await h.read(7);await h.close();if(ascii.decode(m,allowInvalid:true)!='PMTiles')throw const FormatException('Это не PMTiles');final d=await getApplicationDocumentsDirectory();final dir=Directory(d.path+'/BAKE_MAPS');await dir.create(recursive:true);final tmp=File(dir.path+'/'+mapName+'.part');await f.openRead().pipe(tmp.openWrite());final dst=File(dir.path+'/'+mapName);if(await dst.exists())await dst.delete();final saved=await tmp.rename(dst.path);await sharedChannel.invokeMethod<bool>('setPmtilesPath',{'path':saved.path});await applyMap(saved);}catch(e){if(mounted)setState(()=>error=e.toString());}finally{if(mounted)setState(()=>busy=false);}}
Future<void> chooseCenter()async{final controller=mapController;final renderObject=_mapKey.currentContext?.findRenderObject();if(controller==null||renderObject is! RenderBox)return;final box=renderObject;final p=await controller.toLatLng(Point<double>(box.size.width/2,box.size.height/2));if(!mounted)return;setState(()=>precisionMode=false);await showCatalogue(Point<double>(box.size.width/2,box.size.height/2),p);}
Future<void> locateMe()async{try{if(!await Geolocator.isLocationServiceEnabled()){if(mounted)ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Включите GPS на телефоне.')));return;}var permission=await Geolocator.checkPermission();if(permission==LocationPermission.denied)permission=await Geolocator.requestPermission();if(permission==LocationPermission.denied||permission==LocationPermission.deniedForever){if(mounted)ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Нет разрешения на определение местоположения.')));return;}final position=await Geolocator.getCurrentPosition(locationSettings:const LocationSettings(accuracy:LocationAccuracy.high));currentPosition=position;await updateGpsMarker(position);final controller=mapController;if(controller!=null)await controller.animateCamera(CameraUpdate.newLatLngZoom(LatLng(position.latitude,position.longitude),16));await gpsSubscription?.cancel();gpsSubscription=Geolocator.getPositionStream(locationSettings:const LocationSettings(accuracy:LocationAccuracy.high,distanceFilter:5)).listen((next){currentPosition=next;updateGpsMarker(next);});}catch(e){if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text('Не удалось получить GPS: $e')));}}
Future<void> updateGpsMarker(Position position)async{final controller=mapController;if(controller==null||!loaded)return;final point=LatLng(position.latitude,position.longitude);try{final circle=gpsCircle;if(circle==null){gpsCircle=await controller.addCircle(CircleOptions(geometry:point,circleRadius:9,circleColor:'#168BFF',circleStrokeColor:'#FFFFFF',circleStrokeWidth:3,circleOpacity:1));}else{await controller.updateCircle(circle,CircleOptions(geometry:point));}}catch(_){gpsCircle=null;try{gpsCircle=await controller.addCircle(CircleOptions(geometry:point,circleRadius:9,circleColor:'#168BFF',circleStrokeColor:'#FFFFFF',circleStrokeWidth:3,circleOpacity:1));}catch(__){}}}
void tap(Point<double> screenPoint,LatLng p)async{if(precisionMode)return;if(!sharedReady){ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Сначала подключите общую папку через значок папки.')));return;}if(drawing!=null){if(drawing!.id=='street'){await _addRoadStreet(screenPoint,drawing!,p);}else{setState(()=>vertices.add(p));}}else{showCatalogue(screenPoint,p);}}
Future<void> _addRoadStreet(Point<double> screenPoint,Kind kind,LatLng p)async{
 final controller=mapController;if(controller==null)return;
 try{
  final hits=await controller.queryRenderedFeaturesInRect(Rect.fromCenter(center:Offset(screenPoint.x,screenPoint.y),width:36,height:36),['roads','roads-casing'],null);
  List<dynamic>? chosenLine;
  var bestDistance=double.infinity;
  final tapLatitude=p.latitude;
  final tapLongitude=p.longitude;
  final cosLat=cos(tapLatitude*pi/180);
  for(final raw in hits){
   if(raw is! Map)continue;
   final feature=Map<String,dynamic>.from(raw);
   final props=feature['properties'];
   if(props is Map){
    final hasName=props.entries.any((entry){
     final key=entry.key.toString().toLowerCase();
     final value=entry.value;
     return (key=='name'||key.startsWith('name:'))&&value!=null&&value.toString().trim().isNotEmpty;
    });
    if(hasName)continue;
   }
   final geometry=feature['geometry'];if(geometry is! Map)continue;
   final type=geometry['type'];final coordinates=geometry['coordinates'];
   final candidates=<List<dynamic>>[];
   if(type=='LineString'&&coordinates is List)candidates.add(coordinates);
   if(type=='MultiLineString'&&coordinates is List){for(final part in coordinates){if(part is List)candidates.add(part);}}
   for(final line in candidates){
    if(line.length<2)continue;
    var lineDistance=double.infinity;
    for(var i=0;i<line.length-1;i++){
     final a=line[i],b=line[i+1];
     if(a is! List||b is! List||a.length<2||b.length<2||a[0] is! num||a[1] is! num||b[0] is! num||b[1] is! num)continue;
     final ax=((a[0] as num).toDouble()-tapLongitude)*111320*cosLat;
     final ay=((a[1] as num).toDouble()-tapLatitude)*110540;
     final bx=((b[0] as num).toDouble()-tapLongitude)*111320*cosLat;
     final by=((b[1] as num).toDouble()-tapLatitude)*110540;
     final dx=bx-ax,dy=by-ay,denom=dx*dx+dy*dy;
     final t=denom==0?0:((-(ax*dx+ay*dy))/denom).clamp(0.0,1.0);
     final distance=sqrt((ax+t*dx)*(ax+t*dx)+(ay+t*dy)*(ay+t*dy));
     if(distance<lineDistance)lineDistance=distance;
    }
    if(lineDistance<bestDistance){bestDistance=lineDistance;chosenLine=line;}
   }
  }
  if(chosenLine==null||bestDistance>18){if(mounted)ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Рядом не найдена улица без названия. Приблизьте карту и нажмите на нужную дорогу.')));return;}
  final points=<LatLng>[];
  for(final pair in chosenLine){if(pair is List&&pair.length>=2&&pair[0] is num&&pair[1] is num){points.add(LatLng((pair[1] as num).toDouble(),(pair[0] as num).toDouble()));}}
  if(points.length<2){if(mounted)ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Не удалось прочитать геометрию дороги.')));return;}
  setState(()=>drawing=null);
  await edit(kind,points);
 }catch(e){if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text('Не удалось привязать улицу к дороге: $e')));}
}
Future<void> showCatalogue(Point<double> screenPoint,LatLng p)async{await showModalBottomSheet(context:context,isScrollControlled:true,builder:(ctx)=>SafeArea(child:Padding(padding:const EdgeInsets.all(12),child:Column(mainAxisSize:MainAxisSize.min,children:[const Text('Каталог объектов',style:TextStyle(fontSize:19,fontWeight:FontWeight.bold)),const SizedBox(height:12),GridView.builder(shrinkWrap:true,itemCount:kinds.length,gridDelegate:const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount:3,childAspectRatio:1.2,crossAxisSpacing:7,mainAxisSpacing:7),itemBuilder:(c,i){final k=kinds[i];return InkWell(onTap:(){Navigator.pop(ctx);begin(k,p,screenPoint);},child:Container(decoration:BoxDecoration(color:const Color(0xff292f39),borderRadius:BorderRadius.circular(12)),padding:const EdgeInsets.all(7),child:Column(mainAxisAlignment:MainAxisAlignment.center,children:[Icon(k.icon,color:const Color(0xfff2c94c)),Text(k.title,textAlign:TextAlign.center,style:const TextStyle(fontSize:11)),Text(k.geometry=='Point'?'Точка':k.geometry=='LineString'?'Линия':'Контур',style:const TextStyle(fontSize:9,color:Colors.white54))])));} )]))));}
void begin(Kind k,LatLng p,Point<double> screenPoint){if(k.geometry=='Point'){edit(k,[p]);}else if(k.id=='street'){_addRoadStreet(screenPoint,k,p);}else{setState((){drawing=k;vertices..clear()..add(p);});}}
Future<void> finish()async{final k=drawing;if(k==null)return;final min=k.geometry=='LineString'?2:3;if(vertices.length<min){ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text('Нужно минимум '+min.toString()+' точки')));return;}final pts=List<LatLng>.from(vertices);setState((){drawing=null;vertices.clear();});await edit(k,pts);}
Future<void> edit(Kind k,List<LatLng> pts) async {
  final n=TextEditingController();
  final num=TextEditingController();
  final district=TextEditingController();
  final note=TextEditingController();
  final range=TextEditingController(text:k.id=='camera'?'50':'');
  final bearing=TextEditingController(text:k.id=='camera'?'0':'');
  final angle=TextEditingController(text:k.id=='camera'?'90':'');
  const roadSigns=<String,Map<String,String>>{
    'stop':{'label':'🛑 Стоп','icon':'🛑'},
    'yield':{'label':'🔻 Уступи дорогу','icon':'🔻'},
    'no_entry':{'label':'⛔ Въезд запрещён','icon':'⛔'},
    'speed_20':{'label':'20 км/ч','icon':'20'},
    'speed_40':{'label':'40 км/ч','icon':'40'},
    'speed_60':{'label':'60 км/ч','icon':'60'},
    'speed_80':{'label':'80 км/ч','icon':'80'},
    'pedestrian':{'label':'🚸 Пешеходный переход','icon':'🚸'},
    'no_parking':{'label':'🅿️ Стоянка запрещена','icon':'🅿️'},
    'warning':{'label':'⚠️ Предупреждающий знак','icon':'⚠️'},
  };
  var selectedSign='stop';
  final coordinate=pts.first;
  final coordinateText='Широта: '+coordinate.latitude.toStringAsFixed(6)+'\nДолгота: '+coordinate.longitude.toStringAsFixed(6);
  final house=k.id=='house_number';
  final r=await showDialog<Map<String,String>>(
    context:context,
    builder:(c)=>StatefulBuilder(builder:(c,setDialogState)=>AlertDialog(
      title:Text(k.title),
      content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
        SelectableText(coordinateText,style:const TextStyle(color:Color(0xfff2c94c),fontWeight:FontWeight.w600)),
        Align(alignment:Alignment.centerRight,child:TextButton.icon(onPressed:()=>Clipboard.setData(ClipboardData(text:coordinate.latitude.toStringAsFixed(6)+', '+coordinate.longitude.toStringAsFixed(6))),icon:const Icon(Icons.copy,size:16),label:const Text('Копировать координаты'))),
        if(k.id=='road_sign') DropdownButtonFormField<String>(
          value:selectedSign,
          decoration:const InputDecoration(labelText:'Вид дорожного знака'),
          items:roadSigns.entries.map((e)=>DropdownMenuItem<String>(value:e.key,child:Text(e.value['label']!))).toList(),
          onChanged:(v)=>setDialogState(()=>selectedSign=v??selectedSign),
        ),
        if(k.id=='camera') TextField(controller:range,keyboardType:TextInputType.number,decoration:const InputDecoration(labelText:'Дальность обзора, м (5–300)')),
        if(k.id=='camera') TextField(controller:bearing,keyboardType:TextInputType.number,decoration:const InputDecoration(labelText:'Направление, ° (0 — север)')),
        if(k.id=='camera') TextField(controller:angle,keyboardType:TextInputType.number,decoration:const InputDecoration(labelText:'Угол обзора, ° (10–180)')),
        if(house) TextField(controller:num,autofocus:true,decoration:const InputDecoration(labelText:'Номер дома *')),
        if(k.id!='road_sign') TextField(controller:n,autofocus:!house,decoration:InputDecoration(labelText:house?'Улица (необязательно)':'Название *')),
        if(house) TextField(controller:district,decoration:const InputDecoration(labelText:'Микрорайон / район (необязательно)')),
        TextField(controller:note,decoration:const InputDecoration(labelText:'Примечание')),
      ])),
      actions:[
        TextButton(onPressed:()=>Navigator.pop(c),child:const Text('Отмена')),
        FilledButton(onPressed:(){
          if((house&&num.text.trim().isEmpty)||(k.id!='road_sign'&&!house&&n.text.trim().isEmpty))return;
          Navigator.pop(c,{
            'name':n.text.trim(),'number':num.text.trim(),'district':district.text.trim(),'note':note.text.trim(),
            'range_m':range.text.trim(),'bearing_deg':bearing.text.trim(),'view_angle_deg':angle.text.trim(),
          });
        },child:const Text('Сохранить')),
      ],
    )),
  );
  n.dispose();num.dispose();district.dispose();note.dispose();range.dispose();bearing.dispose();angle.dispose();
  if(r==null)return;
  final coords=pts.map((p)=>[p.longitude,p.latitude]).toList();
  final geom=k.geometry=='Point'?{'type':'Point','coordinates':coords.first}:k.geometry=='LineString'?{'type':'LineString','coordinates':coords}:{'type':'Polygon','coordinates':[[...coords,coords.first]]};
  final sign=roadSigns[selectedSign]!;
  final rangeValue=(int.tryParse(r['range_m']??'50')??50).clamp(5,300);
  final bearingValue=(int.tryParse(r['bearing_deg']??'0')??0).clamp(0,359);
  final angleValue=(int.tryParse(r['view_angle_deg']??'90')??90).clamp(10,180);
  features.add({
    'type':'Feature','id':'bake-'+DateTime.now().microsecondsSinceEpoch.toString(),
    'properties':{
      'kind':k.id,'kind_label':k.title,
      'name':k.id=='road_sign'?sign['label']:r['name'],
      'number':r['number'],'district':r['district'],'note':r['note'],
      if(k.id=='road_sign') 'sign_code':selectedSign,
      if(k.id=='road_sign') 'sign_icon':sign['icon'],
      if(k.id=='camera') 'range_m':rangeValue,
      if(k.id=='camera') 'bearing_deg':bearingValue,
      if(k.id=='camera') 'view_angle_deg':angleValue,
      'source':'BAKE ADMIN','created_at':DateTime.now().toUtc().toIso8601String(),
    },
    'geometry':geom,
  });
  await persist();await refresh();
}
Future<void> chooseSharedFolder()async{try{final uri=await sharedChannel.invokeMethod<String>('selectSharedFolder');if(uri!=null){sharedReady=true;await BakeOfflineGeocoder.instance.close();await BakeOfflineGeocoder.instance.initialize();await readChanges();if(mounted)ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Общая папка подключена. Метки будут храниться отдельно от приложения.')));}}catch(e){if(mounted)setState(()=>error=e.toString());}}
Future<void> persist()async{if(!sharedReady){if(mounted)ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Не сохранено: сначала подключите общую папку.')));return;}final json=jsonEncode({'type':'FeatureCollection','features':features});try{await sharedChannel.invokeMethod('writeSharedEdits',{'json':json});if(mounted)ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Сохранено в общей папке BAKE MAPS')));}catch(e){if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text('Ошибка сохранения: $e')));}}
Future<void> undo()async{if(features.isEmpty)return;features.removeLast();await persist();await refresh();}
Future<void> objects()async{await showModalBottomSheet(context:context,isScrollControlled:true,builder:(ctx)=>SafeArea(child:SizedBox(height:MediaQuery.of(ctx).size.height*.7,child:Column(children:[const Padding(padding:EdgeInsets.all(15),child:Text('Объекты BAKE',style:TextStyle(fontSize:18,fontWeight:FontWeight.bold))),Expanded(child:ListView.builder(itemCount:features.length,itemBuilder:(c,i){final p=features[i]['properties'] as Map<String,dynamic>;final title=(p['number']??'').toString().isNotEmpty?'Дом '+p['number'].toString():(p['name']??p['kind_label']??'Объект').toString();return ListTile(title:Text(title),subtitle:Text((p['kind_label']??'').toString()),trailing:IconButton(icon:const Icon(Icons.delete_outline),onPressed:()async{Navigator.pop(ctx);features.removeAt(i);await persist();await refresh();}));}))]))));}
@override
Widget build(BuildContext c) => Scaffold(
  body: Stack(
    children: [
      if (style != null)
        SizedBox.expand(
          key: _mapKey,
          child: MapLibreMap(
            key: ValueKey(style),
            styleString: style!,
            onMapCreated: (controller) => mapController = controller,
            initialCameraPosition: const CameraPosition(
              target: LatLng(48.0196, 66.9237),
              zoom: 4.1,
            ),
            minMaxZoomPreference: const MinMaxZoomPreference(2, 20),
            compassEnabled: true,
            attributionEnabled: true,
            onMapClick: tap,
            onStyleLoadedCallback: () async {
              await registerBusStopImage();
              gpsCircle = null;
              if (mounted) setState(() => loaded = true);
              final position = currentPosition;
              if (position != null) updateGpsMarker(position);
            },
          ),
        )
      else
        const Center(child: Text('Откройте PMTiles Казахстана')),
      Positioned(
        top: 0,
        left: 0,
        right: 0,
        child: SafeArea(
          top: true,
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'АДМИН · BAKE MAPS',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 0,
                  children: [
                    IconButton(
                      tooltip: 'Точная установка объекта',
                      onPressed: () => setState(
                        () => precisionMode = !precisionMode,
                      ),
                      icon: Icon(
                        Icons.gps_fixed,
                        color: precisionMode
                            ? const Color(0xfff2c94c)
                            : null,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Моё местоположение',
                      onPressed: locateMe,
                      icon: const Icon(Icons.my_location),
                    ),
                    IconButton(
                      tooltip: 'Общая папка для основной карты',
                      onPressed: chooseSharedFolder,
                      icon: const Icon(Icons.folder_shared),
                    ),
                    IconButton(
                      onPressed: busy ? null : openMap,
                      icon: busy
                          ? const CircularProgressIndicator()
                          : const Icon(Icons.folder_open),
                    ),
                    IconButton(
                      onPressed: objects,
                      icon: const Icon(Icons.list_alt),
                    ),
                    IconButton(
                      onPressed: features.isEmpty ? null : undo,
                      icon: const Icon(Icons.undo),
                    ),
                  ],
                ),
                if (error != null)
                  Text(
                    error!,
                    style: const TextStyle(color: Colors.redAccent),
                  ),
                if (drawing != null)
                  Card(
                    child: Row(
                      children: [
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.all(8),
                            child: Text(
                              drawing!.title +
                                  ' · вершин: ' +
                                  vertices.length.toString(),
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: () => setState(() {
                            drawing = null;
                            vertices.clear();
                          }),
                          child: const Text('Отмена'),
                        ),
                        FilledButton(
                          onPressed: finish,
                          child: const Text('Завершить'),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
      if (precisionMode && style != null)
        const Positioned.fill(
          child: IgnorePointer(
            child: Center(
              child: Icon(
                Icons.gps_fixed,
                size: 42,
                color: Color(0xffffd54f),
              ),
            ),
          ),
        ),
      if (precisionMode && style != null)
        Positioned(
          left: 0,
          right: 0,
          bottom: 18,
          child: SafeArea(
            child: Center(
              child: FilledButton.icon(
                onPressed: chooseCenter,
                icon: const Icon(Icons.check),
                label: const Text('Поставить точно здесь'),
              ),
            ),
          ),
        ),
      if (style != null && !loaded && error == null)
        const Center(child: CircularProgressIndicator()),
    ],
  ),
);
}