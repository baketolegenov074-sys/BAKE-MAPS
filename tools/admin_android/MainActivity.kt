package com.bakemaps.bake_maps
import android.app.Activity
import android.content.Intent
import android.net.Uri
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object { private const val CHANNEL = "com.bakemaps.admin/pmtiles"; private const val REQUEST = 7412 }
    private var pending: MethodChannel.Result? = null
    private var server: PmtilesSafRangeServer? = null
    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "selectPmtiles" -> {
                    if (pending != null) { result.error("BUSY", "Picker already open", null); return@setMethodCallHandler }
                    pending = result
                    val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE); type = "*/*"
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                    }
                    startActivityForResult(intent, REQUEST)
                }
                "stopPmtiles" -> { server?.close(); server = null; result.success(null) }
                else -> result.notImplemented()
            }
        }
    }
    @Deprecated("Retained for Android compatibility")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQUEST) return
        val callback = pending; pending = null
        if (resultCode != Activity.RESULT_OK || data?.data == null) { callback?.success(null); return }
        val uri: Uri = data.data!!
        try {
            contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
            server?.close()
            val next = PmtilesSafRangeServer(contentResolver, uri)
            val url = next.start(); server = next
            callback?.success(mapOf("url" to url, "uri" to uri.toString()))
        } catch (e: Exception) {
            callback?.error("PMTILES_OPEN_FAILED", e.message ?: "Cannot open archive", null)
        }
    }
    override fun onDestroy() {
        pending?.success(null); pending = null
        server?.close(); server = null
        super.onDestroy()
    }
}