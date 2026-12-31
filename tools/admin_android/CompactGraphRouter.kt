package com.bakemaps.bake_maps

import android.content.Context
import android.net.Uri
import android.os.ParcelFileDescriptor
import java.io.File
import java.io.FileInputStream
import java.io.BufferedInputStream
import java.util.zip.ZipInputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.channels.FileChannel
import java.util.PriorityQueue
import kotlin.math.*

/**
 * Memory-mapped reader for BAKEIDX1. The 505 MB Kazakhstan graph stays on disk;
 * only the active route search is held in ordinary memory.
 */
class CompactGraphRouter(private val context: Context) : AutoCloseable {
    companion object {
        private const val SHYMKENT_CENTER_LAT = 42.3417
        private const val SHYMKENT_CENTER_LON = 69.5901
        private const val SHYMKENT_CITY_RADIUS_METERS = 16500.0
        private const val DESTINATION_ACCESS_RADIUS_METERS = 500.0
    }
    data class Route(
        val coordinates: List<Pair<Double, Double>>,
        val distanceMeters: Long,
        val durationSeconds: Long,
        val roadNames: List<String>,
        val edgeIndices: List<Int>,
        val segmentSpeedsKmh: List<Int>,
        val endSnapDistanceMeters: Double? = null
    )
    private data class Candidate(val index: Int, val distance: Double)
    private data class QueueItem(val node: Int, val cost: Long, val estimate: Long)
    private var channel: FileChannel? = null
    private var mapped: ByteBuffer? = null
    private var nodeCount = 0
    private var edgeCount = 0
    private var nameCount = 0
    private var spatialCount = 0
    private var nodesOffset = 40L
    private var edgesOffset = 0L
    private var spatialOffset = 0L
    private var names: List<String> = emptyList()

    @Synchronized
    fun open(uri: Uri) {
        close()
        val target = File(context.filesDir, "kazakhstan.bri")
        val raw = requireNotNull(context.contentResolver.openInputStream(uri)) { "Не удалось открыть файл графа" }
        BufferedInputStream(raw).use { input ->
            input.mark(4)
            val signature = ByteArray(4)
            val read = input.read(signature)
            input.reset()
            if (read == 4 && signature[0] == 'P'.code.toByte() && signature[1] == 'K'.code.toByte()) {
                ZipInputStream(input).use { zip ->
                    var entry = zip.nextEntry
                    var found = false
                    while (entry != null) {
                        if (!entry.isDirectory && entry.name.substringAfterLast('/') == "kazakhstan.bri") {
                            target.outputStream().use { output -> zip.copyTo(output, 1024 * 1024) }
                            found = true
                            break
                        }
                        zip.closeEntry()
                        entry = zip.nextEntry
                    }
                    require(found) { "В ZIP не найден kazakhstan.bri" }
                }
            } else {
                target.outputStream().use { output -> input.copyTo(output, 1024 * 1024) }
            }
        }
        openFile(target)
    }

    @Synchronized
    fun openBundledFile(file: File) = openFile(file)

    private fun openFile(file: File) {
        require(file.isFile && file.length() in 41..Int.MAX_VALUE.toLong()) { "Неверный размер файла графа" }
        val ch = FileInputStream(file).channel
        try {
            val data = ch.map(FileChannel.MapMode.READ_ONLY, 0, ch.size()).order(ByteOrder.LITTLE_ENDIAN)
            require(String(ByteArray(8) { data.get(it) }) == "BAKEIDX1") { "Неверный формат графа BAKE" }
            require(data.getInt(8) == 1) { "Версия графа не поддерживается" }
            nodeCount = data.getLong(12).toInt()
            edgeCount = data.getLong(20).toInt()
            nameCount = data.getInt(28)
            spatialCount = data.getLong(32).toInt()
            require(nodeCount > 0 && edgeCount > 0 && nameCount > 0 && spatialCount == nodeCount) { "Повреждённый заголовок графа" }
            edgesOffset = nodesOffset + nodeCount.toLong() * 40L
            var cursor = edgesOffset + edgeCount.toLong() * 16L
            val parsedNames = ArrayList<String>(nameCount)
            repeat(nameCount) {
                require(cursor + 2 <= ch.size()) { "Повреждённый список названий дорог" }
                val length = data.getShort(cursor.toInt()).toInt() and 0xffff
                cursor += 2
                require(cursor + length <= ch.size()) { "Повреждённое название дороги" }
                val bytes = ByteArray(length)
                val view = data.duplicate()
                view.position(cursor.toInt())
                view.get(bytes)
                parsedNames.add(String(bytes, Charsets.UTF_8))
                cursor += length
            }
            spatialOffset = cursor
            require(spatialOffset + spatialCount.toLong() * 16L <= ch.size()) { "Неполный индекс координат" }
            names = parsedNames
            channel = ch
            mapped = data
        } catch (e: Exception) {
            ch.close()
            throw e
        }
    }

    @Synchronized
    fun isReady(): Boolean = mapped != null

    fun calculate(
        startLat: Double, startLon: Double, endLat: Double, endLon: Double,
        excludedEdgeIndex: Int? = null, endRoadName: String? = null,
        excludedEdgeIndices: Set<Int> = emptySet(),
        preferMajorRoads: Boolean = false,
        startBearing: Float? = null,
        startSpeedKmh: Float = 0f,
        preserveStartHeading: Boolean = false,
        requireNearbyEndSnap: Boolean = false,
        maxVisitedNodes: Int = 2_000_000
    ): Route {
        val data = requireNotNull(mapped) { "Сначала загрузите граф Казахстана" }
        // First identify the nearest directed edge without imposing a heading.
        // One-way edges keep their legal graph direction; two-way edges may use
        // the last stable vehicle heading even when the car is currently stopped.
        val routeBearing = startBearing?.takeIf { it.isFinite() && it >= 0f && it < 360f }
        val nearestOriginSnap = snapToRoad(
            startLat, startLon, 60.0,
            currentSpeedKmh = 0f
        )
        val reverseOriginSnap = nearestOriginSnap?.let { reverseDirectedSnap(it) }
        val isBidirectionalStart = reverseOriginSnap != null
        val originSnap = when {
            // On low-speed residential/service roads, choose the legal direction
            // that points toward B. The parked vehicle's last heading must not
            // create a false trip to the next junction before the route begins.
            preserveStartHeading && nearestOriginSnap != null &&
                reverseOriginSnap != null && routeBearing != null -> {
                // During off-route recalculation, keep the direction the vehicle
                // is actually moving in, even on residential/service streets.
                snapToRoad(
                    startLat, startLon, 60.0,
                    bearing = routeBearing,
                    currentSpeedKmh = maxOf(startSpeedKmh, 30f),
                    enforceDirection = true
                ) ?: nearestOriginSnap
            }
            nearestOriginSnap != null && reverseOriginSnap != null && nearestOriginSnap.speedKmh <= 40 -> {
                val destinationBearing = bearingBetween(startLat, startLon, endLat, endLon)
                fun angularDifference(a: Double, b: Double): Double =
                    abs((a - b + 540.0) % 360.0 - 180.0)
                if (angularDifference(reverseOriginSnap.bearing, destinationBearing) <
                    angularDifference(nearestOriginSnap.bearing, destinationBearing)
                ) reverseOriginSnap else nearestOriginSnap
            }
            // On faster two-way roads preserve the existing stable vehicle-heading rule.
            nearestOriginSnap != null && reverseOriginSnap != null && routeBearing != null -> {
                snapToRoad(
                    startLat, startLon, 60.0,
                    bearing = routeBearing,
                    currentSpeedKmh = maxOf(startSpeedKmh, 30f),
                    enforceDirection = true
                ) ?: nearestOriginSnap
            }
            else -> nearestOriginSnap
        }
        // The standard app finishes at the nearest road edge in the graph near B.
        // A* verifies that the selected directed edge is reachable from the vehicle.
        // BAKE ROUTER imports highway=service, including mapped parking aisles and driveways.
        // ADMIN keeps its established heading-aware endpoint selection.
        val endSnap = if (requireNearbyEndSnap) {
            snapToRoad(
                endLat, endLon, DESTINATION_ACCESS_RADIUS_METERS,
                currentSpeedKmh = 0f,
                preferredRoadName = endRoadName
            )
        } else {
            // Keep the established vehicle-heading snap on local roads. A straight A-to-B
            // bearing can point away from the actual approach after bends and cause a
            // needless trip to the end of a residential street before returning to B.
            // Use A-to-B only when the heading-based candidate is a major road.
            val endApproachBearing = bearingBetween(startLat, startLon, endLat, endLon).toFloat()
            val headingEndSnap = routeBearing?.let {
                snapToRoad(
                    endLat, endLon, 180.0,
                    bearing = it,
                    currentSpeedKmh = 30f,
                    preferredRoadName = endRoadName
                )
            }
            val approachEndSnap = snapToRoad(
                endLat, endLon, 180.0,
                bearing = endApproachBearing,
                currentSpeedKmh = 30f,
                preferredRoadName = endRoadName
            )
            val directedEndSnap = if (headingEndSnap != null && headingEndSnap.speedKmh <= 40) {
                headingEndSnap
            } else {
                approachEndSnap ?: headingEndSnap
            }
            // On divided major roads, also inspect the nearest carriageway without a heading.
            // Use the opposite carriageway only when it is itself a major road and at least
            // 3 m closer to B; A* must reach it through legal graph connections.
            val nearestMajorEndSnap = if (directedEndSnap != null && directedEndSnap.speedKmh > 40) {
                snapToRoad(
                    endLat, endLon, 180.0,
                    currentSpeedKmh = 0f,
                    preferredRoadName = endRoadName
                )
            } else {
                null
            }
            when {
                nearestMajorEndSnap != null &&
                    nearestMajorEndSnap.speedKmh > 40 &&
                    nearestMajorEndSnap.distanceMeters + 3.0 < directedEndSnap!!.distanceMeters ->
                    nearestMajorEndSnap
                else -> directedEndSnap ?: snapToRoad(
                    endLat, endLon, 180.0,
                    currentSpeedKmh = 0f,
                    preferredRoadName = endRoadName
                )
            }
        }
        val start = if (originSnap != null) {
            Candidate(originSnap.toNode, 0.0)
        } else {
            nearest(
                data, startLat, startLon,
                maxDistanceMeters = if (requireNearbyEndSnap) 60.0 else 25_000.0,
                cellRadius = if (requireNearbyEndSnap) 1 else 12
            ).also {
                check(it.distance <= 60.0) {
                    "Не удалось привязать начало маршрута к дороге рядом с машиной"
                }
            }
        }
        // Finish at the start-node of the directed edge; append its exact projected point below.
        val end = if (endSnap != null) {
            Candidate(endSnap.fromNode, 0.0)
        } else {
            check(!requireNearbyEndSnap) {
                "Не найден автомобильный подъезд к точке назначения в радиусе 500 м"
            }
            nearest(data, endLat, endLon)
        }
        require(start.index != end.index || endSnap != null) { "Начало и финиш находятся слишком близко" }
        val initialDistance = originSnap?.let { (it.edgeDistance * (1.0 - it.fraction)).roundToLong().coerceAtLeast(0L) } ?: 0L

        val distances = HashMap<Int, Long>(65_536)
        val previous = HashMap<Int, Int>(65_536)
        val previousEdge = HashMap<Int, Int>(65_536)
        val queue = PriorityQueue<QueueItem>(compareBy<QueueItem> { it.estimate }.thenBy { it.cost })
        distances[start.index] = initialDistance
        queue.add(QueueItem(start.index, initialDistance, initialDistance + heuristic(data, start.index, end.index)))
        var reached = false
        var visited = 0
        while (queue.isNotEmpty()) {
            val current = queue.poll()
            if (distances[current.node] != current.cost) continue
            if (current.node == end.index) { reached = true; break }
            if (++visited > maxVisitedNodes) error("Поиск маршрута превысил безопасный лимит")
            val nodeBase = nodesOffset.toInt() + current.node * 40
            val first = data.getLong(nodeBase + 24).toInt()
            val count = data.getInt(nodeBase + 32)
            for (j in 0 until count) {
                val edgeIndex = first + j
                if (edgeIndex == excludedEdgeIndex || edgeIndex in excludedEdgeIndices) continue
                val edgeBase = edgesOffset.toInt() + edgeIndex * 16
                val next = data.getInt(edgeBase)
                val distance = data.getInt(edgeBase + 4).toLong() and 0xffffffffL
                if (next !in 0 until nodeCount) continue
                val fromBase = nodesOffset.toInt() + current.node * 40
                val toBase = nodesOffset.toInt() + next * 40
                val edgeLat = (data.getDouble(fromBase + 8) + data.getDouble(toBase + 8)) * 0.5
                val edgeLon = (data.getDouble(fromBase + 16) + data.getDouble(toBase + 16)) * 0.5
                val speed = normalizeSpeedKmh(data.getShort(edgeBase + 8).toInt() and 0xffff, edgeLat, edgeLon)
                if (speed == 0) continue
                val roadClassPenalty = when {
                    !preferMajorRoads -> 1.0
                    speed <= 20 -> 3.5
                    speed <= 40 -> 1.8
                    else -> 1.0
                }
                val nextCost = current.cost + (distance * roadClassPenalty).roundToLong()
                if (nextCost < (distances[next] ?: Long.MAX_VALUE)) {
                    distances[next] = nextCost
                    previous[next] = current.node
                    previousEdge[next] = edgeIndex
                    queue.add(QueueItem(next, nextCost, nextCost + heuristic(data, next, end.index)))
                }
            }
        }
        check(reached) { "Маршрут по локальному графу не найден" }
        val routeNodes = ArrayList<Int>()
        val routeEdges = ArrayList<Int>()
        var cursor = end.index
        routeNodes.add(cursor)
        while (cursor != start.index) {
            routeEdges.add(previousEdge[cursor] ?: error("Ошибка восстановления маршрута"))
            cursor = previous[cursor] ?: error("Неполный маршрут")
            routeNodes.add(cursor)
        }
        routeNodes.reverse()
        routeEdges.reverse()
        if (originSnap != null) routeEdges.add(0, originSnap.edgeIndex)
        if (endSnap != null) routeEdges.add(endSnap.edgeIndex)
        val coordinates = ArrayList<Pair<Double, Double>>(routeNodes.size + (if (originSnap != null) 1 else 0) + (if (endSnap != null) 1 else 0))
        if (originSnap != null) coordinates.add(originSnap.latitude to originSnap.longitude)
        for (index in routeNodes) {
            val base = nodesOffset.toInt() + index * 40
            coordinates.add(data.getDouble(base + 8) to data.getDouble(base + 16))
        }
        if (endSnap != null) coordinates.add(endSnap.latitude to endSnap.longitude)
        var duration = 0L
        val roadNames = ArrayList<String>()
        for ((edgePosition, edgeIndex) in routeEdges.withIndex()) {
            val base = edgesOffset.toInt() + edgeIndex * 16
            val fullDistance = data.getInt(base + 4).toLong() and 0xffffffffL
            val sourceNode = when {
                originSnap != null && edgePosition == 0 -> originSnap.fromNode
                endSnap != null && edgePosition == routeEdges.lastIndex -> endSnap.fromNode
                else -> routeNodes[edgePosition - (if (originSnap != null) 1 else 0)]
            }
            val targetNode = data.getInt(base)
            val sourceBase = nodesOffset.toInt() + sourceNode * 40
            val targetBase = nodesOffset.toInt() + targetNode * 40
            val edgeLat = (data.getDouble(sourceBase + 8) + data.getDouble(targetBase + 8)) * 0.5
            val edgeLon = (data.getDouble(sourceBase + 16) + data.getDouble(targetBase + 16)) * 0.5
            val speed = normalizeSpeedKmh(data.getShort(base + 8).toInt() and 0xffff, edgeLat, edgeLon).coerceAtLeast(1)
            val segmentDistance = when {
                endSnap != null && edgePosition == routeEdges.lastIndex -> (fullDistance * endSnap.fraction).roundToLong()
                originSnap != null && edgePosition == 0 -> (fullDistance * (1.0 - originSnap.fraction)).roundToLong()
                else -> fullDistance
            }
            duration += ceil(segmentDistance * 3.6 / speed).toLong()
            val nameIndex = data.getInt(base + 10)
            val roadName = names.getOrNull(nameIndex).orEmpty()
            if (roadName.isNotBlank() && roadNames.lastOrNull() != roadName) roadNames.add(roadName)
        }
        val fullPathEdges = routeEdges.drop(if (originSnap != null) 1 else 0).let { if (endSnap != null) it.dropLast(1) else it }
        val routedDistance = fullPathEdges.sumOf { edgeIndex ->
            data.getInt(edgesOffset.toInt() + edgeIndex * 16 + 4).toLong() and 0xffffffffL
        } + initialDistance + (endSnap?.let { (it.edgeDistance * it.fraction).roundToLong() } ?: 0L)
        val segmentSpeedsKmh = routeEdges.mapIndexed { edgePosition, edgeIndex ->
            val edgeBase = edgesOffset.toInt() + edgeIndex * 16
            val sourceNode = when {
                originSnap != null && edgePosition == 0 -> originSnap.fromNode
                endSnap != null && edgePosition == routeEdges.lastIndex -> endSnap.fromNode
                else -> routeNodes[edgePosition - (if (originSnap != null) 1 else 0)]
            }
            val targetNode = data.getInt(edgeBase)
            val sourceBase = nodesOffset.toInt() + sourceNode * 40
            val targetBase = nodesOffset.toInt() + targetNode * 40
            val edgeLat = (data.getDouble(sourceBase + 8) + data.getDouble(targetBase + 8)) * 0.5
            val edgeLon = (data.getDouble(sourceBase + 16) + data.getDouble(targetBase + 16)) * 0.5
            normalizeSpeedKmh(data.getShort(edgeBase + 8).toInt() and 0xffff, edgeLat, edgeLon)
        }
        return Route(coordinates, routedDistance, duration, roadNames, routeEdges, segmentSpeedsKmh, endSnap?.distanceMeters)
    }

    /** Build two distinct detours while discouraging low-speed residential/service links. */
    fun calculateAlternatives(
        startLat: Double, startLon: Double, endLat: Double, endLon: Double,
        endRoadName: String? = null, startBearing: Float? = null, startSpeedKmh: Float = 0f,
        requireNearbyEndSnap: Boolean = false
    ): List<Route> {
        val primary = calculate(
            startLat, startLon, endLat, endLon, endRoadName = endRoadName,
            startBearing = startBearing, startSpeedKmh = startSpeedKmh,
            requireNearbyEndSnap = requireNearbyEndSnap
        )
        val edges = primary.edgeIndices
        if (edges.size < 4) return listOf(primary)
        val candidates = ArrayList<Route>()
        // Alternatives are optional: cap total graph-search work so dense city areas
        // cannot trigger dozens of full-size A* searches after the primary route.
        val centers = listOf(edges.size / 2, edges.size / 4, (edges.size * 3) / 4)
        for (center in centers) {
            for (halfWidth in listOf(7)) {
                val from = (center - halfWidth).coerceAtLeast(1)
                val to = (center + halfWidth).coerceAtMost(edges.lastIndex - 1)
                val blocked = edges.subList(from, to + 1).toSet()
                if (blocked.isEmpty()) continue
                try {
                    val candidate = calculate(
                        startLat, startLon, endLat, endLon,
                        endRoadName = endRoadName,
                        excludedEdgeIndices = blocked,
                        preferMajorRoads = true,
                        startBearing = startBearing,
                        startSpeedKmh = startSpeedKmh,
                        requireNearbyEndSnap = requireNearbyEndSnap,
                        maxVisitedNodes = 250_000
                    )
                    val candidateSet = candidate.edgeIndices.toSet()
                    val overlapsExisting = candidates.any { existing ->
                        val shared = existing.edgeIndices.count { it in candidateSet }
                        shared.toDouble() / candidate.edgeIndices.size.coerceAtLeast(1) > 0.82
                    }
                    if (candidate.edgeIndices != primary.edgeIndices &&
                        candidates.none { it.edgeIndices == candidate.edgeIndices } &&
                        !overlapsExisting &&
                        candidate.distanceMeters <= (primary.distanceMeters * 2.5).toLong()
                    ) {
                        candidates.add(candidate)
                        break
                    }
                } catch (_: Exception) {
                    // Try a wider blocked section or another point on the primary route.
                }
            }
            if (candidates.size >= 2) break
        }
        return listOf(primary) + candidates.sortedBy { it.distanceMeters }.take(2)
    }

    private fun normalizeSpeedKmh(speedKmh: Int, lat: Double, lon: Double): Int {
        val insideShymkent = haversine(SHYMKENT_CENTER_LAT, SHYMKENT_CENTER_LON, lat, lon) <= SHYMKENT_CITY_RADIUS_METERS
        return if (insideShymkent && speedKmh in 65..95) 60 else speedKmh
    }

    data class RoadSnap(val latitude: Double, val longitude: Double, val bearing: Double, val distanceMeters: Double, val fromNode: Int, val toNode: Int, val fraction: Double, val edgeIndex: Int, val edgeDistance: Long, val speedKmh: Int, val nameIndex: Int)

    /** A reverse edge with usable speed means the road permits both directions. */
    private fun hasUsableReverseEdge(fromNode: Int, toNode: Int): Boolean {
        val data = mapped ?: return false
        if (fromNode !in 0 until nodeCount || toNode !in 0 until nodeCount) return false
        val nodeBase = nodesOffset.toInt() + toNode * 40
        val first = data.getLong(nodeBase + 24).toInt()
        val count = data.getInt(nodeBase + 32)
        for (j in 0 until count) {
            val edgeBase = edgesOffset.toInt() + (first + j) * 16
            if (data.getInt(edgeBase) != fromNode) continue
            val fromBase = nodesOffset.toInt() + toNode * 40
            val toBase = nodesOffset.toInt() + fromNode * 40
            val middleLat = (data.getDouble(fromBase + 8) + data.getDouble(toBase + 8)) * 0.5
            val middleLon = (data.getDouble(fromBase + 16) + data.getDouble(toBase + 16)) * 0.5
            val speed = normalizeSpeedKmh(data.getShort(edgeBase + 8).toInt() and 0xffff, middleLat, middleLon)
            if (speed > 0) return true
        }
        return false
    }

    /**
     * Return the reverse directed edge for the exact same physical segment.
     * A missing reverse edge means the road is one-way and must keep its graph direction.
     */
    private fun reverseDirectedSnap(snap: RoadSnap): RoadSnap? {
        val data = mapped ?: return null
        if (snap.toNode !in 0 until nodeCount || snap.fromNode !in 0 until nodeCount) return null
        val nodeBase = nodesOffset.toInt() + snap.toNode * 40
        val first = data.getLong(nodeBase + 24).toInt()
        val count = data.getInt(nodeBase + 32)
        var fallback: RoadSnap? = null
        for (j in 0 until count) {
            val edgeIndex = first + j
            val edgeBase = edgesOffset.toInt() + edgeIndex * 16
            if (data.getInt(edgeBase) != snap.fromNode) continue
            val speed = data.getShort(edgeBase + 8).toInt() and 0xffff
            if (normalizeSpeedKmh(speed, snap.latitude, snap.longitude) == 0) continue
            val nameIndex = data.getInt(edgeBase + 10)
            val fromBase = nodesOffset.toInt() + snap.toNode * 40
            val toBase = nodesOffset.toInt() + snap.fromNode * 40
            val bearing = bearingBetween(
                data.getDouble(fromBase + 8), data.getDouble(fromBase + 16),
                data.getDouble(toBase + 8), data.getDouble(toBase + 16)
            )
            val reverse = RoadSnap(
                snap.latitude, snap.longitude, bearing, snap.distanceMeters,
                snap.toNode, snap.fromNode, 1.0 - snap.fraction,
                edgeIndex, data.getInt(edgeBase + 4).toLong() and 0xffffffffL,
                normalizeSpeedKmh(speed, snap.latitude, snap.longitude), nameIndex
            )
            if (nameIndex == snap.nameIndex) return reverse
            if (fallback == null) fallback = reverse
        }
        return fallback
    }

    /** Match a live GPS fix to the closest directed road segment in the local graph. */
    @Synchronized
    fun snapToRoad(
        latitude: Double,
        longitude: Double,
        maxDistanceMeters: Double = 60.0,
        bearing: Float? = null,
        currentSpeedKmh: Float = 0f,
        preferredRoadName: String? = null,
        enforceDirection: Boolean = false
    ): RoadSnap? {
        val data = mapped ?: return null
        if (!latitude.isFinite() || !longitude.isFinite() || latitude !in -90.0..90.0 || longitude !in -180.0..180.0) return null
        val y = floor((latitude + 90.0) * 100.0).toInt().coerceIn(0, 18_000)
        val x = floor((longitude + 180.0) * 100.0).toInt().coerceIn(0, 36_000)
        val cosLat = cos(Math.toRadians(latitude)).coerceAtLeast(0.01)
        var best: RoadSnap? = null
        var bestScore = Double.POSITIVE_INFINITY
        // One cell in each direction is enough: each cell is approximately 1.1 km.
        for (dy in -1..1) for (dx in -1..1) {
            val cy = y + dy
            val cx = x + dx
            if (cy !in 0..18_000 || cx !in 0..36_000) continue
            val key = cy.toLong() * 36_001L + cx
            var lo = 0
            var hi = spatialCount
            while (lo < hi) {
                val mid = (lo + hi) ushr 1
                if (data.getLong(spatialOffset.toInt() + mid * 16) < key) lo = mid + 1 else hi = mid
            }
            var i = lo
            while (i < spatialCount) {
                val spatialBase = spatialOffset.toInt() + i * 16
                if (data.getLong(spatialBase) != key) break
                val node = data.getInt(spatialBase + 8)
                val nodeBase = nodesOffset.toInt() + node * 40
                val aLat = data.getDouble(nodeBase + 8)
                val aLon = data.getDouble(nodeBase + 16)
                val first = data.getLong(nodeBase + 24).toInt()
                val count = data.getInt(nodeBase + 32)
                for (j in 0 until count) {
                    val edgeBase = edgesOffset.toInt() + (first + j) * 16
                    val target = data.getInt(edgeBase)
                    if (target !in 0 until nodeCount) continue
                    val targetBase = nodesOffset.toInt() + target * 40
                    val bLat = data.getDouble(targetBase + 8)
                    val bLon = data.getDouble(targetBase + 16)
                    val speed = normalizeSpeedKmh(
                        data.getShort(edgeBase + 8).toInt() and 0xffff,
                        (aLat + bLat) * 0.5,
                        (aLon + bLon) * 0.5
                    )
                    if (speed == 0) continue
                    val ax = Math.toRadians(aLon - longitude) * 6_371_000.0 * cosLat
                    val ay = Math.toRadians(aLat - latitude) * 6_371_000.0
                    val bx = Math.toRadians(bLon - longitude) * 6_371_000.0 * cosLat
                    val by = Math.toRadians(bLat - latitude) * 6_371_000.0
                    val vx = bx - ax
                    val vy = by - ay
                    val length2 = vx * vx + vy * vy
                    val t = if (length2 <= 0.0001) 0.0 else (-(ax * vx + ay * vy) / length2).coerceIn(0.0, 1.0)
                    val px = ax + t * vx
                    val py = ay + t * vy
                    val distance = hypot(px, py)
                    val segmentBearing = (Math.toDegrees(atan2(vx, vy)) + 360.0) % 360.0
                    val useDirection = (enforceDirection || currentSpeedKmh >= 28f) && bearing != null && bearing.isFinite()
                    val directionDifference = if (useDirection) {
                        kotlin.math.abs((bearing!!.toDouble() - segmentBearing + 540.0) % 360.0 - 180.0)
                    } else 0.0
                    // For route starts, respect the directed edge: selecting its reverse
                    // can force an unnecessary trip to the next junction and a U-turn.
                    val directionLimit = if (enforceDirection) 105.0 else 65.0
                    if (useDirection && directionDifference > directionLimit) continue
                    val directionPenalty = if (useDirection) directionDifference * 0.35 else 0.0
                    val roadName = names.getOrNull(data.getInt(edgeBase + 10)).orEmpty()
                    val wantedName = preferredRoadName?.trim()?.takeIf { it.isNotEmpty() }
                    val namePenalty = if (wantedName == null || roadName.contains(wantedName, ignoreCase = true) || wantedName.contains(roadName, ignoreCase = true)) 0.0 else 25.0
                    // The snap radius is a physical limit, not a ranking score.
                    // Direction/name preferences may rank valid candidates but must never
                    // make a physically in-range road fail the radius check.
                    if (distance > maxDistanceMeters) continue
                    val rankingScore = distance + directionPenalty + namePenalty
                    if (rankingScore < bestScore) {
                        val snapLat = latitude + Math.toDegrees(py / 6_371_000.0)
                        val snapLon = longitude + Math.toDegrees(px / (6_371_000.0 * cosLat))
                        val bearing = (Math.toDegrees(atan2(vx, vy)) + 360.0) % 360.0
                        bestScore = rankingScore
                        best = RoadSnap(snapLat, snapLon, segmentBearing, distance, node, target, t, first + j, data.getInt(edgeBase + 4).toLong() and 0xffffffffL, speed, data.getInt(edgeBase + 10))
                    }
                }
                i++
            }
        }
        return best
    }

    @Synchronized
    fun roadNameForEdge(edgeIndex: Int): String {
        val data = mapped ?: return ""
        if (edgeIndex !in 0 until edgeCount) return ""
        val nameIndex = data.getInt(edgesOffset.toInt() + edgeIndex * 16 + 10)
        return names.getOrNull(nameIndex).orEmpty()
    }

    private fun nearest(
        data: ByteBuffer,
        latitude: Double,
        longitude: Double,
        maxDistanceMeters: Double = 25_000.0,
        cellRadius: Int = 12
    ): Candidate {
        require(latitude.isFinite() && longitude.isFinite() && latitude in -90.0..90.0 && longitude in -180.0..180.0) { "Неверные координаты" }
        val y = floor((latitude + 90.0) * 100.0).toInt().coerceIn(0, 18_000)
        val x = floor((longitude + 180.0) * 100.0).toInt().coerceIn(0, 36_000)
        var best = Candidate(-1, Double.MAX_VALUE)
        // Keep the legacy window for ADMIN; the standard app uses adjacent cells
        // when snapping the vehicle start (60 m), never a 25 km destination fallback.
        for (dy in -cellRadius..cellRadius) for (dx in -cellRadius..cellRadius) {
            val cy = y + dy
            val cx = x + dx
            if (cy !in 0..18_000 || cx !in 0..36_000) continue
            val key = cy.toLong() * 36_001L + cx
            var lo = 0
            var hi = spatialCount
            while (lo < hi) {
                val mid = (lo + hi) ushr 1
                val value = data.getLong(spatialOffset.toInt() + mid * 16)
                if (value < key) lo = mid + 1 else hi = mid
            }
            var i = lo
            while (i < spatialCount) {
                val base = spatialOffset.toInt() + i * 16
                if (data.getLong(base) != key) break
                val index = data.getInt(base + 8)
                val nodeBase = nodesOffset.toInt() + index * 40
                val lat = data.getDouble(nodeBase + 8)
                val lon = data.getDouble(nodeBase + 16)
                val d = haversine(latitude, longitude, lat, lon)
                if (d < best.distance) best = Candidate(index, d)
                i++
            }
        }
        check(best.index >= 0 && best.distance <= maxDistanceMeters) { "Рядом с точкой не найдена дорога в графе" }
        return best
    }

    private fun bearingBetween(startLat: Double, startLon: Double, endLat: Double, endLon: Double): Double {
        val lat1 = Math.toRadians(startLat)
        val lat2 = Math.toRadians(endLat)
        val dLon = Math.toRadians(endLon - startLon)
        val y = sin(dLon) * cos(lat2)
        val x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        return (Math.toDegrees(atan2(y, x)) + 360.0) % 360.0
    }

    private fun heuristic(data: ByteBuffer, a: Int, b: Int): Long {
        val aa = nodesOffset.toInt() + a * 40
        val bb = nodesOffset.toInt() + b * 40
        return haversine(data.getDouble(aa + 8), data.getDouble(aa + 16), data.getDouble(bb + 8), data.getDouble(bb + 16)).toLong()
    }

    private fun haversine(aLat: Double, aLon: Double, bLat: Double, bLon: Double): Double {
        val p1 = Math.toRadians(aLat)
        val p2 = Math.toRadians(bLat)
        val dp = p2 - p1
        val dl = Math.toRadians(bLon - aLon)
        val a = sin(dp / 2).pow(2) + cos(p1) * cos(p2) * sin(dl / 2).pow(2)
        return 6_371_000.0 * 2.0 * asin(sqrt(a.coerceIn(0.0, 1.0)))
    }

    @Synchronized
    override fun close() {
        mapped = null
        channel?.close()
        channel = null
        names = emptyList()
        nodeCount = 0
        edgeCount = 0
        nameCount = 0
        spatialCount = 0
    }
}
