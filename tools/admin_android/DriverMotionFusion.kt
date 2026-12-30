package com.bakemaps.bake_maps

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.location.Location
import android.os.SystemClock
import kotlin.math.*

/**
 * Short-horizon, display-only motion estimate.
 *
 * Android's rotation-vector sensor fuses device motion sensors. GPS course calibrates
 * the fixed phone-to-vehicle heading offset. Accelerometer and gyroscope freshness
 * are checked before an estimate is allowed. This class never publishes coordinates.
 */
internal class DriverMotionFusion(context: Context) : SensorEventListener {
    private val sensorManager = context.getSystemService(Context.SENSOR_SERVICE) as SensorManager
    private val rotationSensor = sensorManager.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)
    private val accelerometer = sensorManager.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)
    private val gyroscope = sensorManager.getDefaultSensor(Sensor.TYPE_GYROSCOPE)

    private var started = false
    private var azimuthDegrees: Float? = null
    private var headingOffsetDegrees: Float? = null
    private var lastRotationAtMs = 0L
    private var lastAccelerationAtMs = 0L
    private var lastGyroscopeAtMs = 0L
    private var lastGpsFix: Location? = null
    private var lastGpsFixElapsedMs = 0L

    val available: Boolean
        get() = rotationSensor != null && accelerometer != null && gyroscope != null

    @Synchronized
    fun start() {
        if (started || !available) return
        started = true
        sensorManager.registerListener(this, rotationSensor, SensorManager.SENSOR_DELAY_GAME)
        sensorManager.registerListener(this, accelerometer, SensorManager.SENSOR_DELAY_GAME)
        sensorManager.registerListener(this, gyroscope, SensorManager.SENSOR_DELAY_GAME)
    }

    @Synchronized
    fun stop() {
        if (!started) return
        sensorManager.unregisterListener(this)
        started = false
        lastRotationAtMs = 0L
        lastAccelerationAtMs = 0L
        lastGyroscopeAtMs = 0L
    }

    @Synchronized
    fun onGpsFix(location: Location) {
        lastGpsFix = Location(location)
        lastGpsFixElapsedMs = if (location.elapsedRealtimeNanos > 0L) {
            location.elapsedRealtimeNanos / 1_000_000L
        } else {
            SystemClock.elapsedRealtime()
        }

        val azimuth = azimuthDegrees ?: return
        val now = SystemClock.elapsedRealtime()
        if (now - lastRotationAtMs > SENSOR_STALE_MS) return
        if (!location.hasBearing() || !location.hasSpeed() || location.speed < CALIBRATION_SPEED_MPS) return
        if (!location.hasAccuracy() || location.accuracy > MAX_CALIBRATION_ACCURACY_M) return

        val measuredOffset = angleDelta(location.bearing, azimuth)
        val previousOffset = headingOffsetDegrees
        headingOffsetDegrees = if (previousOffset == null) {
            normalizeAngle(measuredOffset)
        } else {
            normalizeAngle(previousOffset + angleDelta(measuredOffset, previousOffset) * CALIBRATION_ALPHA)
        }
    }

    @Synchronized
    fun estimate(): Location? {
        if (!started || !available || headingOffsetDegrees == null) return null
        val gps = lastGpsFix ?: return null
        val now = SystemClock.elapsedRealtime()
        val ageMs = now - lastGpsFixElapsedMs
        if (ageMs !in MIN_GPS_GAP_MS..MAX_DEAD_RECKONING_MS) return null
        if (now - lastRotationAtMs > SENSOR_STALE_MS ||
            now - lastAccelerationAtMs > SENSOR_STALE_MS ||
            now - lastGyroscopeAtMs > SENSOR_STALE_MS) return null
        if (!gps.hasSpeed() || gps.speed < MIN_MOVING_SPEED_MPS) return null
        if (!gps.hasAccuracy() || gps.accuracy > MAX_GPS_ACCURACY_M) return null

        val deviceAzimuth = azimuthDegrees ?: return null
        val heading = normalizeAngle(deviceAzimuth + (headingOffsetDegrees ?: return null))
        val distance = gps.speed.toDouble() * ageMs / 1_000.0
        val predicted = destination(gps.latitude, gps.longitude, heading.toDouble(), distance)
        val estimatedAccuracy = gps.accuracy + ageMs / 1_000f * ACCURACY_GROWTH_MPS
        if (estimatedAccuracy > MAX_ESTIMATED_ACCURACY_M) return null

        return Location("bake-inertial").apply {
            latitude = predicted.first
            longitude = predicted.second
            accuracy = estimatedAccuracy
            speed = gps.speed
            bearing = heading
            setBearing(heading)
            time = System.currentTimeMillis()
            setElapsedRealtimeNanos(SystemClock.elapsedRealtimeNanos())
        }
    }

    override fun onSensorChanged(event: SensorEvent) {
        val now = SystemClock.elapsedRealtime()
        when (event.sensor.type) {
            Sensor.TYPE_ROTATION_VECTOR -> {
                val rotationMatrix = FloatArray(9)
                val orientation = FloatArray(3)
                SensorManager.getRotationMatrixFromVector(rotationMatrix, event.values)
                SensorManager.getOrientation(rotationMatrix, orientation)
                azimuthDegrees = normalizeAngle(Math.toDegrees(orientation[0].toDouble()).toFloat())
                lastRotationAtMs = now
            }
            Sensor.TYPE_ACCELEROMETER -> lastAccelerationAtMs = now
            Sensor.TYPE_GYROSCOPE -> lastGyroscopeAtMs = now
        }
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit

    private fun destination(latitude: Double, longitude: Double, bearingDegrees: Double, distanceMeters: Double): Pair<Double, Double> {
        val angularDistance = distanceMeters / EARTH_RADIUS_METERS
        val bearing = Math.toRadians(bearingDegrees)
        val lat1 = Math.toRadians(latitude)
        val lon1 = Math.toRadians(longitude)
        val lat2 = asin(sin(lat1) * cos(angularDistance) + cos(lat1) * sin(angularDistance) * cos(bearing))
        val lon2 = lon1 + atan2(
            sin(bearing) * sin(angularDistance) * cos(lat1),
            cos(angularDistance) - sin(lat1) * sin(lat2)
        )
        val normalizedLongitude = ((Math.toDegrees(lon2) + 540.0) % 360.0) - 180.0
        return Math.toDegrees(lat2) to normalizedLongitude
    }

    private fun normalizeAngle(value: Float): Float = ((value % 360f) + 360f) % 360f
    private fun angleDelta(target: Float, source: Float): Float = ((target - source + 540f) % 360f) - 180f

    companion object {
        private const val EARTH_RADIUS_METERS = 6_371_000.0
        private const val CALIBRATION_SPEED_MPS = 3.0f
        private const val MIN_MOVING_SPEED_MPS = 2.5f
        private const val MAX_CALIBRATION_ACCURACY_M = 15f
        private const val MAX_GPS_ACCURACY_M = 20f
        private const val MAX_ESTIMATED_ACCURACY_M = 35f
        private const val ACCURACY_GROWTH_MPS = 3f
        private const val CALIBRATION_ALPHA = 0.04f
        private const val MIN_GPS_GAP_MS = 1_200L
        private const val MAX_DEAD_RECKONING_MS = 2_800L
        private const val SENSOR_STALE_MS = 1_000L
    }
}
