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
    private data class SearchState(val node: Int, val incomingEdge: Int)
    private data class QueueItem(val state: SearchState, val cost: Long, val estimate: Long)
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
    private var prohibitedTurns: Set<Long> = emptySet()
    private var onlyTurns: Map<Int, Set<Int>> = emptyMap()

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
            val extensionOffset = spatialOffset + spatialCount.toLong() * 16L
            val parsedProhibited = HashSet<Long>()
            val parsedOnly = HashMap<Int, MutableSet<Int>>()
            if (extensionOffset + 16L <= ch.size()) {
                val signature = ByteArray(8)
                val signatureView = data.duplicate()
                signatureView.position(extensionOffset.toInt())
                signatureView.get(signature)
                if (String(signature, Charsets.US_ASCII) == "BAKETRN1") {
                    val count = data.getLong((extensionOffset + 8L).toInt())
                    require(count in 0..20_000_000L) { "Некорректное число ограничений поворота" }
                    require(extensionOffset + 16L + count * 12L <= ch.size()) { "Повреждённая таблица ограничений поворота" }
                    var offset = extensionOffset + 16L
                    repeat(count.toInt()) {
                        val from = data.getInt(offset.toInt())
                        val to = data.getInt((offset + 4L).toInt())
                        val only = data.getInt((offset + 8L).toInt()) != 0
                        require(from in 0 until edgeCount && to in 0 until edgeCount) { "Ограничение ссылается на неизвестное ребро" }
                        if (only) parsedOnly.getOrPut(from) { HashSet() }.add(to)
                        else parsedProhibited.add((from.toLong() shl 32) or (to.toLong() and 0xffffffffL))
                        offset += 12L
                    }
                }
            }
            names = parsedNames
            prohibitedTurns = parsedProhibited
            onlyTurns = parsedOnly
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
        forcedEndSnap: RoadSnap? = null
    ): Route {
        val data = requireNotNull(mapped) { "Сначала загрузите граф Казахстана" }
        val routeBearing = startBearing?.takeIf { it.isFinite() && startSpeedKmh >= 3f }
            ?: bearingBetween(startLat, startLon, endLat, endLon).toFloat()
        val originSnap = snapToRoad(
            startLat, startLon, 100.0,
            bearing = routeBearing,
            currentSpeedKmh = maxOf(startSpeedKmh, 30f),
            enforceDirection = true
        )
        // Evaluate several nearby destination edges. A geometrically closest edge
        // is not necessarily reachable from the legal carriageway side.
        if (forcedEndSnap == null) {
            val endCandidates = snapToRoadCandidates(
                endLat, endLon, 180.0, preferredRoadName = endRoadName, limit = 16
            )
            val reachable = endCandidates.mapNotNull { candidate ->
                try {
                    calculate(
                        startLat, startLon, endLat, endLon,
                        excludedEdgeIndex = excludedEdgeIndex,
                        endRoadName = endRoadName,
                        excludedEdgeIndices = excludedEdgeIndices,
                        preferMajorRoads = preferMajorRoads,
                        startBearing = startBearing,
                        startSpeedKmh = startSpeedKmh,
                        forcedEndSnap = candidate
                    )
                } catch (_: Exception) {
                    null
                }
            }
            return reachable.minByOrNull { route ->
                val endSpeed = route.segmentSpeedsKmh.lastOrNull() ?: 0
                route.distanceMeters.toDouble() +
                    (route.endSnapDistanceMeters ?: 0.0) +
                    roadPreferencePenaltyMeters(endSpeed)
            } ?: error("Нет законного подъезда к точке назначения по выбранной улице")
        }
        val endSnap = forcedEndSnap
        // Both endpoints must snap to directed graph edges; never connect by straight-line nearest-node fallback.
        val start = Candidate(requireNotNull(originSnap) {
            "Рядом с точкой старта не найдено подходящее направленное ребро дороги"
        }.toNode, 0.0)
        // Finish at the start-node of the directed edge; append its exact projected point below.
        val end = Candidate(requireNotNull(endSnap) {
            "Рядом с точкой назначения не найдено подходящее направленное ребро дороги"
        }.fromNode, 0.0)
        require(start.index != end.index || endSnap != null) { "Начало и финиш находятся слишком близко" }
        val initialDistance = originSnap?.let { (it.edgeDistance * (1.0 - it.fraction)).roundToLong().coerceAtLeast(0L) } ?: 0L

        // Search state includes the incoming directed edge. A node-only key can
        // discard a valid arrival direction at junctions and makes turn rules impossible.
        val startState = SearchState(start.index, originSnap?.edgeIndex ?: -1)
        val distances = HashMap<SearchState, Long>(65_536)
        val previous = HashMap<SearchState, SearchState>(65_536)
        val previousEdge = HashMap<SearchState, Int>(65_536)
        val queue = PriorityQueue<QueueItem>(compareBy<QueueItem> { it.estimate }.thenBy { it.cost })
        distances[startState] = initialDistance
        queue.add(QueueItem(startState, initialDistance, initialDistance + heuristic(data, start.index, end.index)))
        var reachedState: SearchState? = null
        var visited = 0
        while (queue.isNotEmpty()) {
            val current = queue.poll()
            val state = current.state
            if (distances[state] != current.cost) continue
            if (state.node == end.index) {
                val finalEdge = endSnap?.edgeIndex
                val incoming = state.incomingEdge
                val finalTurnAllowed = finalEdge == null || incoming < 0 ||
                    (((incoming.toLong() shl 32) or (finalEdge.toLong() and 0xffffffffL)) !in prohibitedTurns &&
                        (onlyTurns[incoming]?.contains(finalEdge) != false))
                if (finalTurnAllowed) { reachedState = state; break }
            }
            if (++visited > 2_000_000) error("Поиск маршрута превысил безопасный лимит")
            val nodeBase = nodesOffset.toInt() + state.node * 40
            val first = data.getLong(nodeBase + 24).toInt()
            val count = data.getInt(nodeBase + 32)
            for (j in 0 until count) {
                val edgeIndex = first + j
                if (edgeIndex == excludedEdgeIndex || edgeIndex in excludedEdgeIndices) continue
                if (state.incomingEdge >= 0) {
                    val turnKey = (state.incomingEdge.toLong() shl 32) or (edgeIndex.toLong() and 0xffffffffL)
                    if (turnKey in prohibitedTurns) continue
                    val allowed = onlyTurns[state.incomingEdge]
                    if (allowed != null && edgeIndex !in allowed) continue
                }
                val edgeBase = edgesOffset.toInt() + edgeIndex * 16
                val next = data.getInt(edgeBase)
                val distance = data.getInt(edgeBase + 4).toLong() and 0xffffffffL
                if (next !in 0 until nodeCount) continue
                val fromBase = nodesOffset.toInt() + state.node * 40
                val toBase = nodesOffset.toInt() + next * 40
                val edgeLat = (data.getDouble(fromBase + 8) + data.getDouble(toBase + 8)) * 0.5
                val edgeLon = (data.getDouble(fromBase + 16) + data.getDouble(toBase + 16)) * 0.5
                val speed = normalizeSpeedKmh(data.getShort(edgeBase + 8).toInt() and 0xffff, edgeLat, edgeLon)
                if (speed == 0) continue
                // Car routing must strongly prefer mapped motor roads over
                // service/track links commonly used for shoulders and access strips.
                // Keep them available only when they are genuinely needed.
                val roadClassPenalty = when {
                    speed <= 20 -> 4.0
                    speed <= 30 -> 1.8
                    preferMajorRoads && speed <= 40 -> 1.25
                    else -> 1.0
                }
                val nextCost = current.cost + (distance * roadClassPenalty).roundToLong()
                val nextState = SearchState(next, edgeIndex)
                if (nextCost < (distances[nextState] ?: Long.MAX_VALUE)) {
                    distances[nextState] = nextCost
                    previous[nextState] = state
                    previousEdge[nextState] = edgeIndex
                    queue.add(QueueItem(nextState, nextCost, nextCost + heuristic(data, next, end.index)))
                }
            }
        }
        val finalState = requireNotNull(reachedState) { "Маршрут по локальному графу не найден" }
        val routeNodes = ArrayList<Int>()
        val routeEdges = ArrayList<Int>()
        var cursorState = finalState
        routeNodes.add(cursorState.node)
        while (cursorState != startState) {
            routeEdges.add(previousEdge[cursorState] ?: error("Ошибка восстановления маршрута"))
            cursorState = previous[cursorState] ?: error("Неполный маршрут")
            routeNodes.add(cursorState.node)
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
    fun calculateAlternatives(startLat: Double, startLon: Double, endLat: Double, endLon: Double, endRoadName: String? = null): List<Route> {
        val primary = calculate(startLat, startLon, endLat, endLon, endRoadName = endRoadName)
        val edges = primary.edgeIndices
        if (edges.size < 4) return listOf(primary)
        val candidates = ArrayList<Route>()
        val centers = listOf(edges.size / 4, edges.size / 2, (edges.size * 3) / 4, edges.size / 3, (edges.size * 2) / 3)
        for (center in centers) {
            for (halfWidth in listOf(2, 4, 7, 10, 14)) {
                val from = (center - halfWidth).coerceAtLeast(1)
                val to = (center + halfWidth).coerceAtMost(edges.lastIndex - 1)
                val blocked = edges.subList(from, to + 1).toSet()
                if (blocked.isEmpty()) continue
                try {
                    val candidate = calculate(
                        startLat, startLon, endLat, endLon,
                        endRoadName = endRoadName,
                        excludedEdgeIndices = blocked,
                        preferMajorRoads = true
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
    ): RoadSnap? = snapToRoadCandidates(
        latitude, longitude, maxDistanceMeters, bearing, currentSpeedKmh,
        preferredRoadName, enforceDirection, 1
    ).firstOrNull()

    /** Return several geometrically close directed edges for connectivity-aware destination matching. */
    @Synchronized
    private fun snapToRoadCandidates(
        latitude: Double,
        longitude: Double,
        maxDistanceMeters: Double,
        bearing: Float? = null,
        currentSpeedKmh: Float = 0f,
        preferredRoadName: String? = null,
        enforceDirection: Boolean = false,
        limit: Int = 8
    ): List<RoadSnap> {
        val data = mapped ?: return emptyList()
        if (!latitude.isFinite() || !longitude.isFinite() || latitude !in -90.0..90.0 || longitude !in -180.0..180.0) return emptyList()
        val y = floor((latitude + 90.0) * 100.0).toInt().coerceIn(0, 18_000)
        val x = floor((longitude + 180.0) * 100.0).toInt().coerceIn(0, 36_000)
        val cosLat = cos(Math.toRadians(latitude)).coerceAtLeast(0.01)
        val candidates = LinkedHashMap<Int, Pair<RoadSnap, Double>>()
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
                    val edgeIndex = first + j
                    val edgeBase = edgesOffset.toInt() + edgeIndex * 16
                    val target = data.getInt(edgeBase)
                    if (target !in 0 until nodeCount) continue
                    val targetBase = nodesOffset.toInt() + target * 40
                    val bLat = data.getDouble(targetBase + 8)
                    val bLon = data.getDouble(targetBase + 16)
                    val speed = normalizeSpeedKmh(data.getShort(edgeBase + 8).toInt() and 0xffff, (aLat + bLat) * 0.5, (aLon + bLon) * 0.5)
                    if (speed == 0) continue
                    val ax = Math.toRadians(aLon - longitude) * 6_371_000.0 * cosLat
                    val ay = Math.toRadians(aLat - latitude) * 6_371_000.0
                    val bx = Math.toRadians(bLon - longitude) * 6_371_000.0 * cosLat
                    val by = Math.toRadians(bLat - latitude) * 6_371_000.0
                    val vx = bx - ax
                    val vy = by - ay
                    val length2 = vx * vx + vy * vy
                    val fraction = if (length2 <= 0.0001) 0.0 else (-(ax * vx + ay * vy) / length2).coerceIn(0.0, 1.0)
                    val px = ax + fraction * vx
                    val py = ay + fraction * vy
                    val distance = hypot(px, py)
                    if (distance > maxDistanceMeters) continue
                    val segmentBearing = (Math.toDegrees(atan2(vx, vy)) + 360.0) % 360.0
                    val useDirection = (enforceDirection || currentSpeedKmh >= 28f) && bearing != null && bearing.isFinite()
                    val directionDifference = if (useDirection) kotlin.math.abs((bearing!!.toDouble() - segmentBearing + 540.0) % 360.0 - 180.0) else 0.0
                    val directionLimit = if (enforceDirection) 105.0 else 65.0
                    if (useDirection && directionDifference > directionLimit) continue
                    val roadNameIndex = data.getInt(edgeBase + 10)
                    val roadName = names.getOrNull(roadNameIndex).orEmpty()
                    val wantedName = preferredRoadName?.trim()?.takeIf { it.isNotEmpty() }
                    val nameMatches = wantedName == null || (roadName.isNotBlank() && (roadName.contains(wantedName, ignoreCase = true) || wantedName.contains(roadName, ignoreCase = true)))
                    val namePenalty = if (nameMatches) 0.0 else 1000.0
                    val speedPenalty = roadPreferencePenaltyMeters(speed)
                    val score = distance + (if (useDirection) directionDifference * 0.35 else 0.0) + speedPenalty + namePenalty
                    val snapLat = latitude + Math.toDegrees(py / 6_371_000.0)
                    val snapLon = longitude + Math.toDegrees(px / (6_371_000.0 * cosLat))
                    val snap = RoadSnap(snapLat, snapLon, segmentBearing, distance, node, target, fraction, edgeIndex, data.getInt(edgeBase + 4).toLong() and 0xffffffffL, speed, roadNameIndex)
                    val previous = candidates[edgeIndex]
                    if (previous == null || score < previous.second) candidates[edgeIndex] = snap to score
                }
                i++
            }
        }
        val wanted = preferredRoadName?.trim()?.takeIf { it.isNotEmpty() }
        val values = candidates.values.toList()
        val matching = if (wanted == null) values else values.filter { (snap, _) ->
            val roadName = names.getOrNull(snap.nameIndex).orEmpty()
            roadName.isNotBlank() &&
                (roadName.contains(wanted, ignoreCase = true) || wanted.contains(roadName, ignoreCase = true))
        }
        // A selected address may name a building or district rather than the
        // nearest routable carriageway. Prefer matching street edges, but do not
        // block routing when no edge carries that exact name: route to the
        // nearest reachable road and let the route search find a legal approach.
        val pool = if (matching.isNotEmpty()) {
            matching + values.filter { candidate -> matching.none { it.first.edgeIndex == candidate.first.edgeIndex } }
        } else {
            values
        }
        return pool.sortedBy { it.second }.take(limit).map { it.first }
    }

    /** Penalty in equivalent metres: prefer proper motor-road edges to service/track links. */
    private fun roadPreferencePenaltyMeters(speedKmh: Int): Double = when {
        speedKmh <= 0 -> 1000.0
        speedKmh <= 20 -> 120.0
        speedKmh <= 30 -> 35.0
        else -> 0.0
    }

    @Synchronized
    fun roadNameForEdge(edgeIndex: Int): String {
        val data = mapped ?: return ""
        if (edgeIndex !in 0 until edgeCount) return ""
        val nameIndex = data.getInt(edgesOffset.toInt() + edgeIndex * 16 + 10)
        return names.getOrNull(nameIndex).orEmpty()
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
        prohibitedTurns = emptySet()
        onlyTurns = emptyMap()
        nodeCount = 0
        edgeCount = 0
        nameCount = 0
        spatialCount = 0
    }
}
