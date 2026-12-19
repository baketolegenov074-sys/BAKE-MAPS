package com.bakemaps.bake_maps
import android.app.Activity
import android.content.Intent
import android.net.Uri
import java.io.File
import androidx.documentfile.provider.DocumentFile
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "com.bakemaps.admin/pmtiles"
        private const val REQUEST_PMTILES = 7412
        private const val REQUEST_SHARED_FOLDER = 7413
        private const val PREFS = "bake_maps_shared"
        private const val TREE_URI = "tree_uri"
        private const val MAP_TREE_URI = "map_tree_uri"
    }
    private var pending: MethodChannel.Result? = null
    private var pendingFolder: MethodChannel.Result? = null
    private var server: PmtilesSafRangeServer? = null
    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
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
        server?.close(); server = null
        super.onDestroy()
    }
}