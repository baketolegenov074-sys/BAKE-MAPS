package com.bakemaps.bake_maps
import android.app.Activity
import android.content.Intent
import android.location.Location
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.OpenableColumns
import java.io.File
import androidx.documentfile.provider.DocumentFile
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.sin

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "com.bakemaps.admin/pmtiles"
        private const val REQUEST_PMTILES = 7412
        private const val REQUEST_SHARED_FOLDER = 7413
        private const val REQUEST_ROUTER_GRAPH = 7414
        private const val ROUTER_CHANNEL = "com.bakemaps.bake_maps/router"
        private const val MOTION_EVENTS_CHANNEL = "com.bakemaps.bake_maps/motion/events"
        private const val PREFS = "bake_maps_shared"
        private const val TREE_URI = "tree_uri"
        private const val MAP_TREE_URI = "map_tree_uri"
    }
    private var pending: MethodChannel.Result? = null
    private var pendingFolder: MethodChannel.Result? = null
    private var pendingGraph: MethodChannel.Result? = null
    private val routerScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val compactRouter by lazy { CompactGraphRouter(this) }
    private val motionFusion by lazy { DriverMotionFusion(this) }
    private var motionEventSink: EventChannel.EventSink? = null
    private var motionFusionRunning = false
    private val motionHandler = Handler(Looper.getMainLooper())
    private val motionPoll = object : Runnable {
        override fun run() {
            if (!motionFusionRunning || motionEventSink == null) return
            motionFusion.estimate()?.let { estimate ->
                motionEventSink?.success(mapOf(
                    "latitude" to estimate.latitude,
                    "longitude" to estimate.longitude,
                    "accuracy" to estimate.accuracy.toDouble(),
                    "speed" to estimate.speed.toDouble(),
                    "bearing" to estimate.bearing.toDouble()
                ))
            }
            motionHandler.postDelayed(this, 50L)
        }
    }
    private var server: PmtilesSafRangeServer? = null
    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        EventChannel(engine.dartExecutor.binaryMessenger, MOTION_EVENTS_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    motionEventSink = events
                    if (motionFusionRunning && events != null) {
                        motionHandler.removeCallbacks(motionPoll)
                        motionHandler.post(motionPoll)
                    }
                }
                override fun onCancel(arguments: Any?) {
                    motionEventSink = null
                    motionHandler.removeCallbacks(motionPoll)
                    motionFusionRunning = false
                    motionFusion.stop()
                }
            })
        MethodChannel(engine.dartExecutor.binaryMessenger, ROUTER_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "startMotionFusion" -> {
                    if (packageName.endsWith(".admin")) {
                        result.success(false)
                    } else {
                        motionFusion.start()
                        motionFusionRunning = motionFusion.available
                        if (motionFusionRunning && motionEventSink != null) {
                            motionHandler.removeCallbacks(motionPoll)
                            motionHandler.post(motionPoll)
                        }
                        result.success(motionFusion.available)
                    }
                }
                "stopMotionFusion" -> {
                    motionHandler.removeCallbacks(motionPoll)
                    motionFusionRunning = false
                    motionFusion.stop()
                    result.success(true)
                }
                "motionGpsFix" -> {
                    if (!packageName.endsWith(".admin")) {
                        try {
                            val latitude = call.argument<Double>("latitude") ?: error("Missing latitude")
                            val longitude = call.argument<Double>("longitude") ?: error("Missing longitude")
                            val accuracy = call.argument<Double>("accuracy") ?: 999.0
                            val speed = call.argument<Double>("speed") ?: 0.0
                            val bearing = call.argument<Double>("bearing")
                            val timestamp = call.argument<Long>("timestamp") ?: System.currentTimeMillis()
                            val ageMs = (System.currentTimeMillis() - timestamp).coerceAtLeast(0L)
                            val location = Location("gps").apply {
                                this.latitude = latitude
                                this.longitude = longitude
                                this.accuracy = accuracy.toFloat()
                                this.speed = speed.toFloat().coerceAtLeast(0f)
                                if (bearing != null && bearing.isFinite() && bearing in 0.0..360.0) {
                                    setBearing(bearing.toFloat())
                                }
                                time = timestamp
                                setElapsedRealtimeNanos(
                                    (SystemClock.elapsedRealtimeNanos() - ageMs * 1_000_000L).coerceAtLeast(0L)
                                )
                            }
                            motionFusion.onGpsFix(location)
                            result.success(true)
                        } catch (error: Exception) {
                            result.error("MOTION_GPS_FIX_FAILED", error.message, null)
                        }
                    } else {
                        result.success(false)
                    }
                }
                "setNavigationScreenOn" -> {
                    val keepOn = call.arguments as? Boolean ?: false
                    runOnUiThread {
                        if (keepOn) window.addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        else window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        result.success(true)
                    }
                }
                // The user selects BAKEIDX1 once. Keep the file in filesDir and
                // reopen it automatically whenever Android recreates the activity.
                "initRouter" -> routerScope.launch {
                    val ready = withContext(Dispatchers.IO) {
                        try {
                            if (compactRouter.isReady()) {
                                true
                            } else {
                                val savedGraph = File(filesDir, "kazakhstan.bri")
                                if (!savedGraph.isFile || savedGraph.length() < 41L) {
                                    false
                                } else {
                                    compactRouter.openBundledFile(savedGraph)
                                    compactRouter.isReady()
                                }
                            }
                        } catch (_: Exception) {
                            try { compactRouter.close() } catch (_: Exception) {}
                            false
                        }
                    }
                    result.success(mapOf("ready" to ready))
                }
                "pickAndImportGraph" -> {
                    if (pendingGraph != null) result.error("BUSY", "Выбор графа уже открыт", null)
                    else {
                        pendingGraph = result
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "*/*"
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                        }
                        startActivityForResult(intent, REQUEST_ROUTER_GRAPH)
                    }
                }
                "buildRoute" -> routerScope.launch {
                    try {
                        val startLat = call.argument<Double>("startLat") ?: error("Не задана начальная широта")
                        val startLon = call.argument<Double>("startLon") ?: error("Не задана начальная долгота")
                        val endLat = call.argument<Double>("endLat") ?: error("Не задана конечная широта")
                        val endLon = call.argument<Double>("endLon") ?: error("Не задана конечная долгота")
                        val payload = withContext(Dispatchers.Default) {
                            check(compactRouter.isReady()) { "Граф дорог не загружен" }
                            val startBearing = call.argument<Double>("startBearing")?.toFloat()
                            val startSpeedKmh = call.argument<Double>("startSpeedKmh")?.toFloat() ?: 0f
                            val preserveStartHeading = call.argument<Boolean>("preserveStartHeading") ?: false
                            val route = compactRouter.calculate(
                                startLat, startLon, endLat, endLon,
                                startBearing = startBearing,
                                startSpeedKmh = startSpeedKmh,
                                preserveStartHeading = preserveStartHeading,
                                requireNearbyEndSnap = !packageName.endsWith(".admin")
                            )
                            mapOf(
                                "points" to route.coordinates.map { listOf(it.first, it.second) },
                                "distanceMeters" to route.distanceMeters.toDouble(),
                                "endSnapDistanceMeters" to route.endSnapDistanceMeters,
                                "durationSeconds" to route.durationSeconds.toDouble(),
                                "steps" to buildRouteSteps(route)
                            )
                        }
                        result.success(payload)
                    } catch (error: Exception) {
                        val message = error.message ?: "Не удалось построить маршрут"
                        if (message == "Граф дорог не загружен") result.error("GRAPH_NOT_READY", message, null)
                        else result.error("ROUTE_BUILD_FAILED", message, null)
                    }
                }
                "buildRouteAlternatives" -> routerScope.launch {
                    try {
                        val startLat = call.argument<Double>("startLat") ?: error("Не задана начальная широта")
                        val startLon = call.argument<Double>("startLon") ?: error("Не задана начальная долгота")
                        val endLat = call.argument<Double>("endLat") ?: error("Не задана конечная широта")
                        val endLon = call.argument<Double>("endLon") ?: error("Не задана конечная долгота")
                        val startBearing = call.argument<Double>("startBearing")?.toFloat()
                        val startSpeedKmh = call.argument<Double>("startSpeedKmh")?.toFloat() ?: 0f
                        val routes = withContext(Dispatchers.Default) {
                            check(compactRouter.isReady()) { "Граф дорог не загружен" }
                            compactRouter.calculateAlternatives(
                                startLat, startLon, endLat, endLon,
                                startBearing = startBearing,
                                startSpeedKmh = startSpeedKmh,
                                requireNearbyEndSnap = !packageName.endsWith(".admin")
                            )
                        }
                        result.success(mapOf("routes" to routes.map { route ->
                            mapOf(
                                "points" to route.coordinates.map { listOf(it.first, it.second) },
                                "distanceMeters" to route.distanceMeters.toDouble(),
                                "endSnapDistanceMeters" to route.endSnapDistanceMeters,
                                "durationSeconds" to route.durationSeconds.toDouble(),
                                "steps" to buildRouteSteps(route)
                            )
                        }))
                    } catch (error: Exception) {
                        val message = error.message ?: "Не удалось построить варианты маршрута"
                        if (message == "Граф дорог не загружен") result.error("GRAPH_NOT_READY", message, null)
                        else result.error("ROUTE_BUILD_FAILED", message, null)
                    }
                }
                "snapToRoad" -> routerScope.launch {
                    try {
                        val latitude = call.argument<Double>("latitude") ?: error("Не задана широта")
                        val longitude = call.argument<Double>("longitude") ?: error("Не задана долгота")
                        val maxDistance = call.argument<Double>("maxDistanceMeters") ?: 60.0
                        val bearing = call.argument<Double>("bearing")?.toFloat()
                        val speedKmh = call.argument<Double>("speedKmh")?.toFloat() ?: 0f
                        val snap = withContext(Dispatchers.Default) {
                            if (!compactRouter.isReady()) null
                            else compactRouter.snapToRoad(
                                latitude = latitude,
                                longitude = longitude,
                                maxDistanceMeters = maxDistance.coerceIn(1.0, 60.0),
                                bearing = bearing,
                                currentSpeedKmh = speedKmh
                            )
                        }
                        result.success(snap?.let {
                            mapOf(
                                "latitude" to it.latitude,
                                "longitude" to it.longitude,
                                "bearing" to it.bearing,
                                "distanceMeters" to it.distanceMeters,
                                "speedKmh" to it.speedKmh
                            )
                        })
                    } catch (_: Exception) {
                        result.success(null)
                    }
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "hasSharedFolder" -> {
                    result.success(
                        if (packageName.endsWith(".admin")) sharedRoot()?.exists() == true
                        else readAdminSharedEdits() != null
                    )
                }
                "setPmtilesPath" -> {
                    try {
                        if (!packageName.endsWith(".admin")) throw SecurityException("ADMIN only")
                        val rawPath = call.argument<String>("path") ?: throw IllegalArgumentException("Missing PMTiles path")
                        val archive = File(rawPath).canonicalFile
                        val appRoot = File(applicationInfo.dataDir).canonicalFile
                        if (!archive.path.startsWith(appRoot.path + File.separator) ||
                            !archive.isFile || archive.length() <= 0L) {
                            throw SecurityException("PMTiles file is outside ADMIN storage or empty")
                        }
                        getSharedPreferences(PREFS, MODE_PRIVATE).edit()
                            .putString("admin_pmtiles_path", archive.path).apply()
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("PMTILES_PUBLISH_FAILED", e.message, null)
                    }
                }
                "selectPmtiles" -> {
                    if (pending != null) { result.error("BUSY", "Picker already open", null); return@setMethodCallHandler }
                    pending = result
                    val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE); type = "*/*"
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                    }
                    startActivityForResult(intent, REQUEST_PMTILES)
                }
                "selectPmtilesFolder" -> {
                    if (pendingFolder != null) { result.error("BUSY", "Folder picker already open", null); return@setMethodCallHandler }
                    pendingFolder = result
                    val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                    }
                    startActivityForResult(intent, REQUEST_SHARED_FOLDER + 1)
                }
                "startPmtilesFileServer" -> {
                    try {
                        val rawPath = call.argument<String>("path")
                            ?: throw IllegalArgumentException("Missing PMTiles path")
                        val archive = File(rawPath).canonicalFile
                        val appRoot = filesDir.canonicalFile
                        if (!archive.path.startsWith(appRoot.path + File.separator) ||
                            !archive.isFile || archive.length() <= 0L) {
                            throw SecurityException("PMTiles file is outside app storage or empty")
                        }
                        server?.close()
                        val next = PmtilesSafRangeServer(archive)
                        val url = next.start()
                        server = next
                        result.success(url)
                    } catch (e: Exception) {
                        result.error("PMTILES_LOCAL_SERVER_FAILED", e.message, null)
                    }
                }
                "loadPmtilesFromFolder" -> {
                    try {
                        val url = startPmtilesFromSavedFolder()
                        result.success(url)
                    } catch (e: Exception) { result.error("PMTILES_FOLDER_FAILED", e.message, null) }
                }
                "selectSharedFolder" -> {
                    if (pendingFolder != null) { result.error("BUSY", "Folder picker already open", null); return@setMethodCallHandler }
                    pendingFolder = result
                    val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                    }
                    startActivityForResult(intent, REQUEST_SHARED_FOLDER)
                }
                "copySharedAddressDbToCache" -> {
                    try {
                        val input = if (packageName.endsWith(".admin")) {
                            val file = sharedRoot()?.findFile("addresses.db")
                            if (file != null && file.isFile) contentResolver.openInputStream(file.uri) else null
                        } else {
                            contentResolver.openInputStream(
                                Uri.parse("content://com.bakemaps.bake_maps.admin.shared-edits/addresses.db")
                            )
                        }
                        if (input == null) {
                            result.success(null)
                        } else {
                            val dir = File(cacheDir, "BAKE_MAPS").apply { mkdirs() }
                            val target = File(dir, "addresses.db")
                            val part = File(dir, "addresses.db.part")
                            if (part.exists()) part.delete()
                            input.use { source ->
                                part.outputStream().buffered().use { output ->
                                    source.copyTo(output, 1024 * 1024)
                                }
                            }
                            if (part.length() < 100L) {
                                part.delete()
                                throw IllegalStateException("Файл addresses.db пустой или недоступен")
                            }
                            if (target.exists() && !target.delete()) {
                                part.delete()
                                throw IllegalStateException("Не удалось обновить временную копию addresses.db")
                            }
                            if (!part.renameTo(target)) {
                                part.delete()
                                throw IllegalStateException("Не удалось сохранить временную копию addresses.db")
                            }
                            result.success(target.absolutePath)
                        }
                    } catch (e: Exception) {
                        result.error("SHARED_ADDRESS_DB_FAILED", e.message, null)
                    }
                }
                "readSharedEdits" -> {
                    try {
                        val json = if (packageName.endsWith(".admin")) {
                            val root = sharedRoot()
                            val file = root?.findFile("changes.geojson")
                            if (file != null && file.isFile) {
                                contentResolver.openInputStream(file.uri)?.bufferedReader()?.use { it.readText() }
                            } else null
                        } else {
                            readAdminSharedEdits()
                        }
                        result.success(json)
                    } catch (e: Exception) { result.error("SHARED_READ_FAILED", e.message, null) }
                }
                "writeSharedEdits" -> {
                    try {
                        val json = call.argument<String>("json") ?: "{}"
                        val root = sharedRoot() ?: throw IllegalStateException("Сначала выберите общую папку BAKE_MAPS")
                        val file = root.findFile("changes.geojson") ?: root.createFile("application/geo+json", "changes.geojson")
                            ?: throw IllegalStateException("Не удалось создать changes.geojson")
                        contentResolver.openOutputStream(file.uri, "wt")!!.bufferedWriter().use { it.write(json) }
                        result.success(true)
                    } catch (e: Exception) { result.error("SHARED_WRITE_FAILED", e.message, null) }
                }
                "stopPmtiles" -> { server?.close(); server = null; result.success(null) }
                else -> result.notImplemented()
            }
        }
    }
    private fun buildRouteSteps(route: CompactGraphRouter.Route): List<Map<String, Any>> {
        val points = route.coordinates
        if (points.isEmpty()) return emptyList()
        fun location(point: Pair<Double, Double>) = listOf(point.second, point.first)
        fun bearing(a: Pair<Double, Double>, b: Pair<Double, Double>): Double {
            val lat1 = Math.toRadians(a.first)
            val lat2 = Math.toRadians(b.first)
            val dLon = Math.toRadians(b.second - a.second)
            return (Math.toDegrees(atan2(sin(dLon) * cos(lat2),
                cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon))) + 360.0) % 360.0
        }
        val steps = mutableListOf<Map<String, Any>>()
        steps.add(mapOf("location" to location(points.first()), "distance" to 0.0, "name" to "",
            "maneuver" to mapOf("type" to "depart", "modifier" to "straight"),
            "instruction" to "Начните движение"))
        for (index in 1 until points.lastIndex) {
            val delta = (bearing(points[index], points[index + 1]) -
                bearing(points[index - 1], points[index]) + 540.0) % 360.0 - 180.0
            if (abs(delta) >= 30.0) {
                val modifier = if (delta > 0) "right" else "left"
                val edgeIndex = route.edgeIndices.getOrNull(index)
                    ?: route.edgeIndices.getOrNull(index - 1)
                val roadName = edgeIndex?.let { compactRouter.roadNameForEdge(it) }.orEmpty()
                steps.add(mapOf("location" to location(points[index]), "distance" to 0.0, "name" to roadName,
                    "maneuver" to mapOf("type" to "turn", "modifier" to modifier),
                    "instruction" to if (modifier == "right") "Поверните направо" else "Поверните налево"))
            }
        }
        if (points.size > 1) steps.add(mapOf("location" to location(points.last()), "distance" to 0.0, "name" to "",
            "maneuver" to mapOf("type" to "arrive", "modifier" to "straight"),
            "instruction" to "Вы прибыли в пункт назначения"))
        return steps
    }

    private fun startPmtilesFromSavedFolder(): String? {
        // The standard app reads the PMTiles archive owned by ADMIN through its provider.
        if (!packageName.endsWith(".admin")) {
            try {
                val uri = Uri.parse("content://com.bakemaps.bake_maps.admin.shared-edits/kazakhstan.pmtiles")
                server?.close()
                val next = PmtilesSafRangeServer(contentResolver, uri)
                val url = next.start()
                server = next
                return url
            } catch (_: Exception) {
                // Preserve the older folder-based import as a fallback.
            }
        }
        val raw = getSharedPreferences(PREFS, MODE_PRIVATE).getString(MAP_TREE_URI, null) ?: return null
        val root = DocumentFile.fromTreeUri(this, Uri.parse(raw)) ?: return null
        val file = findPmtiles(root, 0) ?: return null
        server?.close()
        val next = PmtilesSafRangeServer(contentResolver, file.uri)
        val url = next.start()
        server = next
        return url
    }

    private fun findPmtiles(folder: DocumentFile, depth: Int): DocumentFile? {
        if (depth > 3) return null
        val files = folder.listFiles()
        files.firstOrNull { it.isFile && it.name.equals("kazakhstan.pmtiles", ignoreCase = true) }?.let { return it }
        for (child in files) {
            if (child.isDirectory) {
                val found = findPmtiles(child, depth + 1)
                if (found != null) return found
            }
        }
        return null
    }

    private fun sharedRoot(): DocumentFile? {
        val raw = getSharedPreferences(PREFS, MODE_PRIVATE).getString(TREE_URI, null) ?: return null
        return DocumentFile.fromTreeUri(this, Uri.parse(raw))
    }

    // The standard app reads the ADMIN app's saved GeoJSON through its read-only provider.
    // SAF folder grants are app-specific, so this avoids asking the user to select the folder twice.
    private fun readAdminSharedEdits(): String? {
        if (packageName.endsWith(".admin")) return null
        return try {
            val uri = Uri.parse("content://com.bakemaps.bake_maps.admin.shared-edits/changes")
            contentResolver.call(uri, "readSharedEdits", null, null)?.getString("json")
        } catch (_: Exception) {
            null
        }
    }
    @Deprecated("Retained for Android compatibility")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQUEST_ROUTER_GRAPH) {
            val callback = pendingGraph
            pendingGraph = null
            if (resultCode != Activity.RESULT_OK || data?.data == null) {
                callback?.success(mapOf("ready" to compactRouter.isReady(), "cancelled" to true))
                return
            }
            val uri = data.data!!
            routerScope.launch {
                try {
                    val ready = withContext(Dispatchers.IO) {
                        val displayName = contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                            ?.use { cursor -> if (cursor.moveToFirst()) cursor.getString(0) else null }
                        require(displayName?.endsWith(".bri", ignoreCase = true) == true) { "Выберите файл с расширением .bri" }
                        val target = File(filesDir, "kazakhstan.bri")
                        val part = File(filesDir, "kazakhstan.bri.part")
                        part.delete()
                        contentResolver.openInputStream(uri)?.use { input ->
                            part.outputStream().buffered().use { output -> input.copyTo(output, 1024 * 1024) }
                        } ?: error("Не удалось открыть выбранный файл")
                        val validator = CompactGraphRouter(this@MainActivity)
                        try { validator.openBundledFile(part) } finally { validator.close() }
                        compactRouter.close()
                        if (target.exists() && !target.delete()) error("Не удалось заменить старый граф")
                        if (!part.renameTo(target)) error("Не удалось сохранить граф в памяти приложения")
                        compactRouter.openBundledFile(target)
                        compactRouter.isReady()
                    }
                    callback?.success(mapOf("ready" to ready, "cancelled" to false))
                } catch (error: Exception) {
                    File(filesDir, "kazakhstan.bri.part").delete()
                    callback?.error("GRAPH_IMPORT_FAILED", error.message ?: "Не удалось загрузить граф", null)
                }
            }
            return
        }
        if (requestCode == REQUEST_SHARED_FOLDER + 1) {
            val callback = pendingFolder; pendingFolder = null
            if (resultCode != Activity.RESULT_OK || data?.data == null) { callback?.success(false); return }
            val uri = data.data!!
            try {
                val flags = data.flags and Intent.FLAG_GRANT_READ_URI_PERMISSION
                contentResolver.takePersistableUriPermission(uri, flags)
                getSharedPreferences(PREFS, MODE_PRIVATE).edit().putString(MAP_TREE_URI, uri.toString()).apply()
                callback?.success(true)
            } catch (e: Exception) { callback?.error("PMTILES_FOLDER_FAILED", e.message, null) }
            return
        }
        if (requestCode == REQUEST_SHARED_FOLDER) {
            val callback = pendingFolder; pendingFolder = null
            if (resultCode != Activity.RESULT_OK || data?.data == null) { callback?.success(null); return }
            val uri = data.data!!
            try {
                val flags = data.flags and (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                contentResolver.takePersistableUriPermission(uri, flags)
                getSharedPreferences(PREFS, MODE_PRIVATE).edit().putString(TREE_URI, uri.toString()).apply()
                callback?.success(uri.toString())
            } catch (e: Exception) { callback?.error("SHARED_FOLDER_FAILED", e.message, null) }
            return
        }
        if (requestCode != REQUEST_PMTILES) return
        val callback = pending; pending = null
        if (resultCode != Activity.RESULT_OK || data?.data == null) { callback?.success(null); return }
        val uri: Uri = data.data!!
        try {
            contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
            server?.close()
            val next = PmtilesSafRangeServer(contentResolver, uri)
            val url = next.start(); server = next
            callback?.success(mapOf("url" to url, "uri" to uri.toString()))
        } catch (e: Exception) { callback?.error("PMTILES_OPEN_FAILED", e.message ?: "Cannot open archive", null) }
    }
    override fun onDestroy() {
        pending?.success(null); pending = null
        pendingFolder?.success(null); pendingFolder = null
        pendingGraph?.success(null); pendingGraph = null
        routerScope.cancel()
        motionHandler.removeCallbacks(motionPoll)
        motionFusionRunning = false
        motionFusion.stop()
        motionEventSink = null
        try { compactRouter.close() } catch (_: Exception) {}
        server?.close(); server = null
        super.onDestroy()
    }
}